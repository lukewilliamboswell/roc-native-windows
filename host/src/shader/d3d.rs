use super::native::{Display, Snapshot};
use super::native::{FrameSize, Sampling};
use crate::Result;
use crate::raster::Pixels;
use crate::shader::bytecode::Reflection;
use std::collections::BTreeMap;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::sync::Arc;
use windows::Win32::Foundation::HMODULE;
use windows::Win32::Graphics::Direct3D::{
    D3D_DRIVER_TYPE, D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP, D3D_FEATURE_LEVEL_11_0,
    D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST,
};
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_ALPHA_MODE_PREMULTIPLIED;
use windows::Win32::Graphics::Dxgi::Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC};
use windows::Win32::Graphics::Dxgi::{
    DXGI_PRESENT, DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_EFFECT_FLIP_SEQUENTIAL,
    DXGI_USAGE_RENDER_TARGET_OUTPUT, IDXGIAdapter, IDXGIDevice, IDXGIFactory2, IDXGISwapChain1,
};
use windows::Win32::Graphics::Dxgi::{
    DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT, IDXGISwapChain2,
};
use windows_core::Interface;
use windows_sys::Win32::System::Threading::WaitForSingleObject;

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
    target: Option<Target>,
    flip: Option<Flip>,
}

struct Flip {
    ready: OwnedHandle,
    size: FrameSize,
    chain: IDXGISwapChain1,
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
    staging: ID3D11Texture2D,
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
        let color = if direct.is_some() {
            state.target = None;
            if state.flip.as_ref().is_none_or(|flip| flip.size != size) {
                state.flip = Some(
                    self.flip(size)
                        .map_err(|err| format!("create shader swapchain: {err}"))?,
                );
            }
            let flip = state.flip.as_ref().unwrap();
            // SAFETY: DXGI signals room for another queued frame. Bound the
            // wait so that a lost device cannot prevent worker shutdown.
            unsafe {
                WaitForSingleObject(flip.ready.as_raw_handle(), 100);
            }
            &flip.color
        } else {
            state.flip = None;
            if state
                .target
                .as_ref()
                .is_none_or(|target| target.size != size)
            {
                state.target = Some(self.target(size)?);
            }
            &state.target.as_ref().unwrap().color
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
                flip.chain
                    .Present(1, DXGI_PRESENT(0))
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
            ctx.CopyResource(&target.staging, &target.texture);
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
        let staging = D3D11_TEXTURE2D_DESC {
            Usage: D3D11_USAGE_STAGING,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            ..texture_desc(size)
        };
        let mut texture = None;
        let mut readback = None;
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
            self.device
                .CreateTexture2D(&staging, None, Some(&mut readback))
                .map_err(|err| format!("create shader readback texture: {err}"))?;
        }
        Ok(Target {
            size,
            texture: texture.unwrap(),
            color: color.ok_or("missing Direct3D color view")?,
            staging: readback.ok_or("missing Direct3D staging texture")?,
        })
    }

    fn readback(&self, target: &Target) -> Result<Arc<Pixels>> {
        let FrameSize { width, height } = target.size;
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
