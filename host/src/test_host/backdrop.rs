//! Window backdrops: a system material or a baked shader drives the top-level
//! window ground and feeds the single-surface `SceneHost` compositor.

use super::*;
use crate::backdrop::Material;
use crate::theme::ground;
use crate::work::Op;
use windows_sys::Win32::Foundation::RECT;

const LIGHT: &str = "light;0,120,215;system;system;system;system;system;standard";
const DARK: &str = "dark;0,120,215;system;system;system;system;system;standard";

/// A single-surface page with text on the window ground and a card box.
fn page(c: &mut Commands) {
    c.element(3, CONTENT, 0, "prim-box")
        .attr(3, "layout-dir", Some("col"))
        .attr(3, "layout-pad", Some("24"))
        .attr(3, "layout-gap", Some("16"))
        .element(10, 3, 0, "prim-text")
        .text(11, 10, 0, "On the ground")
        .element(12, 3, 0, "prim-box")
        .attr(12, "fill-bg", Some("255,255,255,255"))
        .attr(12, "layout-pad", Some("16"))
        .element(13, 12, 0, "prim-box")
        .attr(13, "spec-kind", Some("file-button"))
        .attr(13, "a11y-name", Some("On a card"));
}

#[test]
fn system_backdrop_applies_and_solid_restores() {
    let mut host = TestHost::mount(LIGHT, |c| {
        page(c);
        c.attr(WINDOW, "backdrop", Some("mica-alt"));
    });
    let window = host.window();
    let Some((material, _)) = ground::current(window) else {
        // Windows 10 keeps the solid ground.
        assert!(!ground::supported(Material::MicaAlt));
        return;
    };
    assert_eq!(material, Material::MicaAlt);

    let work = host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("solid"));
    });
    assert!(ground::current(window).is_none(), "{work}");
    assert_eq!(work.get(Op::RedrawMaterial), 1, "{work}");
    assert_eq!(work.get(Op::RedrawAllChildren), 1, "{work}");
}

// The Fluent gallery changes both accent and custom palette while the
// underlying material and light/dark scheme stay the same.
#[test]
fn fluent_palette_changes_preserve_the_composited_background() {
    const DEFAULT: &str =
        "0,120,212;243,243,243/251,251,251/27,27,27/32,32,32/43,43,43/255,255,255";
    const IRIS: &str = "99,91,255;244,243,251/252,252,255/28,26,46/26,25,38/36,35,54/244,243,255";
    for mode in ["light", "dark"] {
        let appearance =
            |palette: &str| format!("{mode};{palette};system;system;system;rounded;standard");
        for backdrop in ["mica", "mica-alt", "acrylic", "solid"] {
            let mut host = TestHost::mount(&appearance(DEFAULT), |c| {
                page(c);
                c.attr(WINDOW, "backdrop", Some(backdrop));
            });
            crate::native::shown_by_app(host.window(), true);
            for palette in [IRIS, DEFAULT] {
                let old = ground::current(host.window());
                let work = host.apply(|c| {
                    c.attr(WINDOW, "appearance", Some(&appearance(palette)));
                });
                if let Some((material, old_key)) = old {
                    let (current, key) = ground::current(host.window()).unwrap();
                    assert_eq!(current, material);
                    assert_ne!(key, old_key, "the new palette must reach the compositor");
                }
                work.at_most(&[
                    (Op::DwmSet, 0),
                    (Op::FrameChanged, 0),
                    (Op::InvalidateErase, 0),
                    (Op::RedrawErase, 0),
                    (Op::RedrawAllChildren, 0),
                    (Op::RedrawMaterial, 0),
                ]);
            }
            crate::native::shown_by_app(host.window(), false);
        }
    }
}

#[test]
fn a_solid_window_does_no_ground_work() {
    let mut host = TestHost::mount(LIGHT, page);
    host.resync();
    assert!(ground::current(host.window()).is_none());
    let work = host.apply(|c| {
        c.attr(WINDOW, "appearance", Some(DARK));
    });
    work.at_most(&[(Op::PlanVisit, 0)]);
    assert!(ground::current(host.window()).is_none());
}

fn assets() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .unwrap()
        .join("examples")
        .join("fluent")
        .join("assets")
}

/// Poll the shader worker until the backdrop's bake shows, as the pump
/// does while shader work is pending.
fn bake(host: &mut TestHost) {
    let start = std::time::Instant::now();
    while !crate::shader::ready() || !ground::baked(host.window()) {
        host.surface_mut().poll_shaders();
        assert!(
            start.elapsed() < std::time::Duration::from_secs(30),
            "the backdrop did not bake"
        );
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
}

#[test]
fn shader_backdrop_bakes_once_and_rebakes_on_param_change() {
    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, page);
    host.surface_mut().set_assets(assets());
    host.apply(|c| {
        c.attr(
            WINDOW,
            "backdrop",
            Some("shader\nglow.cso\nhue=0.6\nstrength=1"),
        );
    });
    let window = host.window();
    let (material, key) = ground::current(window).unwrap();
    assert_eq!(material, Material::Shader);
    assert!(!crate::shader::ready(), "the first bake is pending");
    bake(&mut host);
    let sample = RECT {
        left: 0,
        top: 0,
        right: 16,
        bottom: 16,
    };
    let before = ground::backdrop_under(window, sample, key).unwrap();
    let first_pixel = before[0];

    // A new hue only bakes again without restyling or touching DWM.
    let work = host.apply(|c| {
        c.attr(
            WINDOW,
            "backdrop",
            Some("shader\nglow.cso\nhue=0.1\nstrength=1"),
        );
    });
    work.at_most(&[
        (Op::PlanVisit, 0),
        (Op::StyleVisit, 0),
        (Op::SetProp, 0),
        (Op::Invalidate, 0),
        (Op::DwmSet, 0),
        (Op::RedrawMaterial, 0),
    ]);
    assert!(!crate::shader::ready(), "a parameter change bakes again");
    bake(&mut host);
    let after = ground::backdrop_under(window, sample, key).unwrap();
    assert_ne!(after[0], first_pixel, "the new hue shows");

    // An unchanged sync bakes nothing.
    host.resync();
    assert!(crate::shader::ready());
    crate::shader::shutdown();
}

#[test]
fn a_failed_bake_leaves_solid_ground() {
    crate::shader::register_for_tests();
    let mut host = TestHost::mount(LIGHT, page);
    host.surface_mut().set_assets(assets());
    host.apply(|c| {
        c.attr(WINDOW, "backdrop", Some("shader\nmissing.cso"));
    });
    let window = host.window();
    assert_eq!(
        ground::current(window).map(|(m, _)| m),
        Some(Material::Shader)
    );
    let start = std::time::Instant::now();
    while !crate::shader::ready() {
        host.surface_mut().poll_shaders();
        assert!(start.elapsed() < std::time::Duration::from_secs(30));
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    host.surface_mut().poll_shaders();
    assert!(!ground::baked(window));
    crate::shader::shutdown();
}
