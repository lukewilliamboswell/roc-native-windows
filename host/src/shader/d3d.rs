use super::motion::Pacing;
use super::native::{Display, Snapshot};
use super::native::{FrameSize, Sampling};
use crate::Result;
use crate::raster::Pixels;
use crate::shader::bytecode::Reflection;
use std::collections::BTreeMap;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::sync::Arc;
use windows::Win32::Foundation::{HANDLE, HMODULE};
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL_11_0,
    D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
};
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_ALPHA_MODE_PREMULTIPLIED;
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::{
    DXGI_ERROR_WAS_STILL_DRAWING, DXGI_PRESENT_DO_NOT_WAIT,
    DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT, IDXGISwapChain2,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_PRESENT, DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
    DXGI_USAGE_RENDER_TARGET_OUTPUT, IDXGIAdapter, IDXGIDevice, IDXGIFactory2, IDXGISwapChain1,
};
use windows_core::Interface;
use windows_sys::Win32::Foundation::{WAIT_OBJECT_0, WAIT_TIMEOUT};
use windows_sys::Win32::System::Threading::{CreateEventW, WaitForSingleObject};

const VERTEX_SHADER: &[u8] = include_bytes!("../../shaders/fullscreen.cso");

pub(super) struct Gpu {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    vertex: ID3D11VertexShader,
    point: ID3D11SamplerState,
    linear: ID3D11SamplerState,
}

#[derive(Default)]
pub(super) struct ViewGpu {
    program: Option<(Arc<Program>, Shader)>,
    source: [Option<Texture>; 2],
    target: Option<Readback>,
    benchmark: Option<Benchmark>,
    flip: Option<Flip>,
}

struct Flip {
    ready: OwnedHandle,
    size: FrameSize,
    chain: IDXGISwapChain1,
    buffer: ID3D11Texture2D,
    color: ID3D11RenderTargetView,
}

pub(super) struct Program {
    pub bytes: Vec<u8>,
    pub reflection: Reflection,
}

struct Shader {
    pixel: ID3D11PixelShader,
    constants: Option<ID3D11Buffer>,
}

struct Texture {
    pixels: Arc<Pixels>,
    resource: ID3D11ShaderResourceView,
}

struct Target {
    size: FrameSize,
    texture: ID3D11Texture2D,
    color: ID3D11RenderTargetView,
}

struct Readback {
    output: Target,
    staging: ID3D11Texture2D,
}

// Bound submission without using display refresh as a clock. The event belongs
// to this offscreen target, so replacing a device or changing modes starts a
// fresh batch. No staging texture or CPU pixel copy is needed here.
struct Benchmark {
    output: Target,
    context: ID3D11DeviceContext3,
    complete: OwnedHandle,
    queued: u8,
}

impl Benchmark {
    const BATCH: u8 = 4;

    fn new(gpu: &Gpu, size: FrameSize) -> Result<Self> {
        let context = gpu
            .context
            .cast()
            .map_err(|e| format!("open shader completion context: {e}"))?;
        // SAFETY: Unnamed, initially unsignaled auto-reset event, owned here.
        let complete = unsafe { CreateEventW(std::ptr::null(), 0, 0, std::ptr::null()) };
        if complete.is_null() {
            return Err(format!(
                "create shader completion event: {}",
                std::io::Error::last_os_error()
            ));
        }
        // SAFETY: CreateEventW returned a valid handle with a single owner.
        let complete = unsafe { OwnedHandle::from_raw_handle(complete) };
        Ok(Self {
            output: gpu.target(size)?,
            context,
            complete,
            queued: 0,
        })
    }

    fn submitted(&mut self) -> Result<()> {
        self.queued += 1;
        if self.queued < Self::BATCH {
            return Ok(());
        }
        self.queued = 0;
        let event = self.complete.as_raw_handle();
        // SAFETY: This worker owns the immediate context and the completion
        // event. Flush1 queues a GPU event query after all preceding draws.
        let wait = unsafe {
            self.context
                .Flush1(D3D11_CONTEXT_TYPE_ALL, Some(HANDLE(event)));
            WaitForSingleObject(event, 500)
        };
        match wait {
            WAIT_OBJECT_0 => Ok(()),
            WAIT_TIMEOUT => Err("shader GPU completion timed out".into()),
            _ => Err(format!(
                "wait for shader GPU: {}",
                std::io::Error::last_os_error()
            )),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(super) enum Driver {
    Hardware,
    Warp,
}

impl Driver {
    fn label(self) -> &'static str {
        match self {
            Self::Hardware => "hardware",
            Self::Warp => "WARP",
        }
    }

    fn kind(self) -> D3D_DRIVER_TYPE {
        match self {
            Self::Hardware => D3D_DRIVER_TYPE_HARDWARE,
            Self::Warp => D3D_DRIVER_TYPE_WARP,
        }
    }
}

impl Gpu {
    pub(super) fn create(driver: Driver) -> Result<Self> {
        let mut device = None;
        let mut context = None;
        // SAFETY: Outputs live across creation and all interfaces are confined
        // to the worker's one rendering thread.
        unsafe {
            D3D11CreateDevice(
                None::<&IDXGIAdapter>,
                driver.kind(),
                HMODULE::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                Some(&[D3D_FEATURE_LEVEL_11_0]),
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                Some(&mut context),
            )
        }
        .map_err(|err| format!("{}: {err}", driver.label()))?;
        Self::from_device(
            device.ok_or("Direct3D returned no device")?,
            context.ok_or("Direct3D returned no immediate context")?,
        )
        .map_err(|err| format!("{}: {err}", driver.label()))
    }

    fn from_device(device: ID3D11Device, context: ID3D11DeviceContext) -> Result<Self> {
        let mut vertex = None;
        // SAFETY: The platform's precompiled vertex shader and output are live.
        unsafe {
            device.CreateVertexShader(
                VERTEX_SHADER,
                None::<&ID3D11ClassLinkage>,
                Some(&mut vertex),
            )
        }
        .map_err(|err| format!("create the fullscreen vertex shader: {err}"))?;
        let point = sampler(&device, D3D11_FILTER_MIN_MAG_MIP_POINT)?;
        let linear = sampler(&device, D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT)?;
        Ok(Self {
            device,
            context,
            vertex: vertex.ok_or("missing fullscreen vertex shader")?,
            point,
            linear,
        })
    }

    pub(super) fn removed(&self) -> bool {
        // SAFETY: This interface is used only on the graphics worker.
        unsafe { self.device.GetDeviceRemovedReason().is_err() }
    }

    pub(super) fn draw(
        &self,
        state: &mut ViewGpu,
        program: &Arc<Program>,
        sources: &[Option<Arc<Pixels>>; 2],
        parameters: &BTreeMap<String, f32>,
        snapshot: &Snapshot,
    ) -> Result<Display> {
        let size = snapshot.size;
        let sampling = snapshot.sampling;
        let constants = program.reflection.constants(parameters)?;
        if !state
            .program
            .as_ref()
            .is_some_and(|(old, _)| Arc::ptr_eq(old, program))
        {
            state.program = Some((program.clone(), self.pixel_shader(program)?));
        }
        for (index, (texture, wanted)) in state.source.iter_mut().zip(sources).enumerate() {
            if !program.reflection.textures[index] {
                *texture = None;
                continue;
            }
            let source = wanted
                .as_ref()
                .ok_or_else(|| format!("shader requires texture slot t{index}"))?;
            if !texture
                .as_ref()
                .is_some_and(|old| Arc::ptr_eq(&old.pixels, source))
            {
                *texture = Some(self.upload(source.clone())?);
            }
        }
        let direct = snapshot.motion.as_ref().filter(|m| m.stepped.is_none());
        let uncapped = direct.is_some_and(|m| {
            m.clock.pacing == Pacing::Uncapped && m.clock.running && m.live.visible()
        });
        if !uncapped {
            state.benchmark = None;
        }
        let color = if direct.is_some() {
            state.target = None;
            if state.flip.as_ref().is_none_or(|flip| flip.size != size) {
                state.flip = Some(
                    self.flip(size)
                        .map_err(|err| format!("create shader swapchain: {err}"))?,
                );
            }
            let flip = state.flip.as_ref().unwrap();
            if uncapped {
                if state
                    .benchmark
                    .as_ref()
                    .is_none_or(|b| b.output.size != size)
                {
                    state.benchmark = Some(Benchmark::new(self, size)?);
                }
                &state.benchmark.as_ref().unwrap().output.color
            } else {
                // SAFETY: DXGI signals room for another queued frame. Bound the
                // wait so that a lost device cannot prevent worker shutdown.
                unsafe {
                    WaitForSingleObject(flip.ready.as_raw_handle(), 100);
                }
                &flip.color
            }
        } else {
            state.flip = None;
            if state
                .target
                .as_ref()
                .is_none_or(|target| target.output.size != size)
            {
                state.target = Some(self.readback_target(size)?);
            }
            &state.target.as_ref().unwrap().output.color
        };
        let shader = &state.program.as_ref().unwrap().1;
        let inputs = state
            .source
            .each_ref()
            .map(|slot| slot.as_ref().map(|texture| texture.resource.clone()));
        let sampler = match sampling {
            Sampling::Nearest => &self.point,
            Sampling::Linear => &self.linear,
        };
        let viewport = D3D11_VIEWPORT {
            Width: size.width as f32,
            Height: size.height as f32,
            MinDepth: 0.0,
            MaxDepth: 1.0,
            ..D3D11_VIEWPORT::default()
        };
        // SAFETY: All bindings are owned by this device and stay live while
        // the worker uses its serialized context. The reflected cbuffer spans
        // precisely the bytes passed to UpdateSubresource.
        unsafe {
            let ctx = &self.context;
            if let Some(buffer) = &shader.constants {
                ctx.UpdateSubresource(buffer, 0, None, constants.as_ptr().cast(), 0, 0);
            }
            ctx.IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            ctx.VSSetShader(&self.vertex, None);
            ctx.PSSetShader(&shader.pixel, None);
            ctx.PSSetConstantBuffers(0, Some(std::slice::from_ref(&shader.constants)));
            ctx.PSSetShaderResources(0, Some(&inputs));
            ctx.PSSetSamplers(0, Some(&[Some(sampler.clone())]));
            ctx.RSSetViewports(Some(&[viewport]));
            ctx.OMSetRenderTargets(
                Some(&[Some(color.clone())]),
                None::<&ID3D11DepthStencilView>,
            );
            ctx.ClearRenderTargetView(color, &[0.0, 0.0, 0.0, 0.0]);
            ctx.Draw(3, 0);
            ctx.PSSetShaderResources(0, Some(&[None, None]));
            ctx.PSSetConstantBuffers(0, Some(&[None]));
            ctx.PSSetShader(None::<&ID3D11PixelShader>, None);
            ctx.OMSetRenderTargets(None, None::<&ID3D11DepthStencilView>);
            if let Some(motion) = direct {
                let flip = state.flip.as_ref().unwrap();
                let result = if let Some(benchmark) = &mut state.benchmark {
                    // A busy compositor may skip the preview. Never queue
                    // copies behind a full swapchain or wait for a refresh.
                    let ready = WaitForSingleObject(flip.ready.as_raw_handle(), 0);
                    if ready == WAIT_TIMEOUT {
                        benchmark.submitted()?;
                        return Ok(Display::Presented);
                    }
                    if ready != WAIT_OBJECT_0 {
                        return Err(format!(
                            "poll shader preview: {}",
                            std::io::Error::last_os_error()
                        ));
                    }
                    ctx.CopyResource(&flip.buffer, &benchmark.output.texture);
                    let result = flip.chain.Present(0, DXGI_PRESENT_DO_NOT_WAIT);
                    benchmark.submitted()?;
                    if result == DXGI_ERROR_WAS_STILL_DRAWING {
                        return Ok(Display::Presented);
                    }
                    result
                } else {
                    flip.chain.Present(1, DXGI_PRESENT(0))
                };
                result
                    .ok()
                    .map_err(|err| format!("present shader: {err}"))?;
                let mut chain = motion.live.chain.lock().unwrap();
                if chain.as_ref() != Some(&flip.chain) {
                    *chain = Some(flip.chain.clone());
                    crate::win32::wake_pump();
                }
                return Ok(Display::Presented);
            }
            let target = state.target.as_ref().unwrap();
            ctx.CopyResource(&target.staging, &target.output.texture);
            self.readback(target).map(Display::Rendered)
        }
    }

    fn flip(&self, size: FrameSize) -> windows_core::Result<Flip> {
        // SAFETY: The swapchain and its output view belong to this worker's device.
        // Only DirectComposition on the UI thread also holds the swapchain.
        unsafe {
            let factory: IDXGIFactory2 = self
                .device
                .cast::<IDXGIDevice>()?
                .GetAdapter()?
                .GetParent()?;
            let desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: size.width,
                Height: size.height,
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: 2,
                Scaling: DXGI_SCALING_STRETCH,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
                AlphaMode: DXGI_ALPHA_MODE_PREMULTIPLIED,
                Flags: DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT.0 as u32,
                ..Default::default()
            };
            let chain = factory.CreateSwapChainForComposition(&self.device, &desc, None)?;
            let paced = chain.cast::<IDXGISwapChain2>()?;
            paced.SetMaximumFrameLatency(1)?;
            let ready = paced.GetFrameLatencyWaitableObject();
            if ready.is_invalid() {
                return Err(windows_core::Error::from_thread());
            }
            let ready = OwnedHandle::from_raw_handle(ready.0);
            let buffer: ID3D11Texture2D = chain.GetBuffer(0)?;
            let mut color = None;
            self.device
                .CreateRenderTargetView(&buffer, None, Some(&mut color))?;
            Ok(Flip {
                ready,
                size,
                chain,
                buffer,
                color: color.unwrap(),
            })
        }
    }

    fn pixel_shader(&self, program: &Program) -> Result<Shader> {
        let mut pixel = None;
        let mut constants = None;
        // SAFETY: Both output slots are writable, and compiled input remains live.
        unsafe {
            self.device
                .CreatePixelShader(
                    &program.bytes,
                    None::<&ID3D11ClassLinkage>,
                    Some(&mut pixel),
                )
                .map_err(|err| format!("create pixel shader: {err}"))?;
            if program.reflection.width != 0 {
                let desc = D3D11_BUFFER_DESC {
                    ByteWidth: program.reflection.width as u32,
                    Usage: D3D11_USAGE_DEFAULT,
                    BindFlags: D3D11_BIND_CONSTANT_BUFFER.0 as u32,
                    ..D3D11_BUFFER_DESC::default()
                };
                self.device
                    .CreateBuffer(&desc, None, Some(&mut constants))
                    .map_err(|err| format!("create shader constants: {err}"))?;
            }
        }
        Ok(Shader {
            pixel: pixel.ok_or("missing Direct3D pixel shader")?,
            constants,
        })
    }

    fn upload(&self, pixels: Arc<Pixels>) -> Result<Texture> {
        let size = FrameSize {
            width: pixels.width,
            height: pixels.height,
        };
        let desc = D3D11_TEXTURE2D_DESC {
            Usage: D3D11_USAGE_IMMUTABLE,
            BindFlags: D3D11_BIND_SHADER_RESOURCE.0 as u32,
            ..texture_desc(size)
        };
        let data = D3D11_SUBRESOURCE_DATA {
            pSysMem: pixels.bgra.as_ptr().cast(),
            SysMemPitch: size.width * 4,
            SysMemSlicePitch: 0,
        };
        let mut texture = None;
        let mut resource = None;
        // SAFETY: Raster dimensions and strides were checked by the decoder.
        // CreateTexture2D copies the immutable data synchronously.
        unsafe {
            self.device
                .CreateTexture2D(&desc, Some(&data), Some(&mut texture))
                .map_err(|err| format!("upload shader texture: {err}"))?;
            self.device
                .CreateShaderResourceView(
                    texture.as_ref().ok_or("missing Direct3D texture")?,
                    None,
                    Some(&mut resource),
                )
                .map_err(|err| format!("bind shader texture: {err}"))?;
        }
        Ok(Texture {
            pixels,
            resource: resource.ok_or("missing Direct3D texture view")?,
        })
    }

    fn target(&self, size: FrameSize) -> Result<Target> {
        let output = D3D11_TEXTURE2D_DESC {
            Usage: D3D11_USAGE_DEFAULT,
            BindFlags: D3D11_BIND_RENDER_TARGET.0 as u32,
            ..texture_desc(size)
        };
        let mut texture = None;
        let mut color = None;
        // SAFETY: The bounded descriptors and writable outputs are live.
        unsafe {
            self.device
                .CreateTexture2D(&output, None, Some(&mut texture))
                .map_err(|err| format!("create shader color target: {err}"))?;
            self.device
                .CreateRenderTargetView(
                    texture.as_ref().ok_or("missing Direct3D color texture")?,
                    None,
                    Some(&mut color),
                )
                .map_err(|err| format!("create shader color view: {err}"))?;
        }
        Ok(Target {
            size,
            texture: texture.unwrap(),
            color: color.ok_or("missing Direct3D color view")?,
        })
    }

    fn readback_target(&self, size: FrameSize) -> Result<Readback> {
        let staging = D3D11_TEXTURE2D_DESC {
            Usage: D3D11_USAGE_STAGING,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            ..texture_desc(size)
        };
        let mut readback = None;
        // SAFETY: The staging descriptor and writable output are live.
        unsafe {
            self.device
                .CreateTexture2D(&staging, None, Some(&mut readback))
                .map_err(|err| format!("create shader readback texture: {err}"))?;
        }
        Ok(Readback {
            output: self.target(size)?,
            staging: readback.ok_or("missing Direct3D staging texture")?,
        })
    }

    fn readback(&self, target: &Readback) -> Result<Arc<Pixels>> {
        let FrameSize { width, height } = target.output.size;
        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        let row_bytes = width as usize * 4;
        // SAFETY: The staging surface has CPU read access and contains the
        // copied target; it remains mapped only while we copy the rows.
        unsafe {
            self.context
                .Map(&target.staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))
                .map_err(|err| format!("read back shader frame: {err}"))?;
            if mapped.pData.is_null() || (mapped.RowPitch as usize) < row_bytes {
                self.context.Unmap(&target.staging, 0);
                return Err("invalid Direct3D staging stride".into());
            }
            let mut bgra = Vec::with_capacity(height as usize * row_bytes);
            for row in 0..height as usize {
                let address = mapped
                    .pData
                    .cast::<u8>()
                    .add(row * mapped.RowPitch as usize);
                bgra.extend_from_slice(std::slice::from_raw_parts(address, row_bytes));
            }
            self.context.Unmap(&target.staging, 0);
            Ok(Arc::new(Pixels {
                width,
                height,
                bgra,
            }))
        }
    }
}

fn texture_desc(size: FrameSize) -> D3D11_TEXTURE2D_DESC {
    D3D11_TEXTURE2D_DESC {
        Width: size.width,
        Height: size.height,
        MipLevels: 1,
        ArraySize: 1,
        Format: DXGI_FORMAT_B8G8R8A8_UNORM,
        SampleDesc: DXGI_SAMPLE_DESC {
            Count: 1,
            Quality: 0,
        },
        ..D3D11_TEXTURE2D_DESC::default()
    }
}

fn sampler(device: &ID3D11Device, filter: D3D11_FILTER) -> Result<ID3D11SamplerState> {
    let desc = D3D11_SAMPLER_DESC {
        Filter: filter,
        AddressU: D3D11_TEXTURE_ADDRESS_CLAMP,
        AddressV: D3D11_TEXTURE_ADDRESS_CLAMP,
        AddressW: D3D11_TEXTURE_ADDRESS_CLAMP,
        MaxAnisotropy: 1,
        ComparisonFunc: D3D11_COMPARISON_NEVER,
        MaxLOD: f32::MAX,
        ..D3D11_SAMPLER_DESC::default()
    };
    let mut output = None;
    // SAFETY: The descriptor and writable output stay live during creation.
    unsafe { device.CreateSamplerState(&desc, Some(&mut output)) }
        .map_err(|err| format!("create shader sampler: {err}"))?;
    output.ok_or("missing Direct3D sampler".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::shader::motion::{Clock, Live, Motion};
    use crate::shader::native::Inputs;

    #[test]
    fn warp_uncapped_batches_preview_and_return_to_display_pacing() {
        let gpu = Gpu::create(Driver::Warp).unwrap();
        let bytes = include_bytes!("../../../examples/shaders/assets/shaders/field.cso");
        let program = Arc::new(Program {
            bytes: bytes.to_vec(),
            reflection: Reflection::read(bytes).unwrap(),
        });
        let live = Arc::new(Live::default());
        live.show(true);
        let size = FrameSize {
            width: 96,
            height: 64,
        };
        let mut state = ViewGpu::default();
        let draw = |state: &mut ViewGpu, pacing, running| {
            let clock = Clock {
                running,
                pacing,
                stats: false,
                pointer: false,
            };
            let mut inputs = Inputs::backdrop(std::path::Path::new(""), "field", "", false, 1.0);
            inputs.clock = Some(clock);
            let snapshot = Snapshot {
                motion: Some(Motion {
                    live: live.clone(),
                    clock,
                    stepped: None,
                }),
                revision: 1,
                size,
                inputs,
            };
            let parameters = [
                "aspect",
                "dark",
                "time",
                "dt",
                "frame",
                "mouse_x",
                "mouse_y",
                "mouse_down",
                "speed",
                "gloss",
                "hue",
            ]
            .into_iter()
            .filter(|name| program.reflection.declares(name))
            .map(|name| (name.to_owned(), 1.0))
            .collect();
            let result = gpu.draw(state, &program, &[None, None], &parameters, &snapshot);
            assert!(matches!(result.unwrap(), Display::Presented));
        };
        for n in 1..=2 * Benchmark::BATCH + 1 {
            draw(&mut state, Pacing::Uncapped, true);
            let benchmark = state.benchmark.as_ref().unwrap();
            assert_eq!(benchmark.output.size, size);
            assert_eq!(benchmark.queued, n % Benchmark::BATCH);
            assert!(state.target.is_none());
            assert!(live.chain.lock().unwrap().is_some());
        }
        for (mode, running) in [
            (Pacing::Uncapped, false),
            (Pacing::Cap(30), true),
            (Pacing::DisplaySync, true),
        ] {
            draw(&mut state, mode, running);
            assert!(state.benchmark.is_none());
            draw(&mut state, Pacing::Uncapped, true);
            assert_eq!(state.benchmark.as_ref().unwrap().queued, 1);
        }
    }
}
