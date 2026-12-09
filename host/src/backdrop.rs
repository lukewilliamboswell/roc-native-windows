//! The `backdrop` attribute of `Ui.window`: what fills a window behind its
//! content.
//!
//! The wire form is empty or `solid`, `mica`, `mica-alt`, `acrylic`, or
//! `shader` followed by a newline, the packaged `.cso` asset path and, when
//! the shader takes parameters, a newline and the `name=value` lines that
//! `Ui.shader_view` uses for its `b0` constants.

use crate::Result;

/// The kind of fill a window asks for behind its content.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum Material {
    /// The palette's window color.
    #[default]
    Solid,
    /// Windows 11 Mica (`DWMSBT_MAINWINDOW`).
    Mica,
    /// Windows 11 Mica Alt (`DWMSBT_TABBEDWINDOW`).
    MicaAlt,
    /// Windows 11 Acrylic (`DWMSBT_TRANSIENTWINDOW`).
    Acrylic,
    /// A packaged pixel shader baked once per size, scheme or parameter
    /// change.
    Shader,
}

#[cfg_attr(not(windows), allow(dead_code))]
impl Material {
    /// Whether the desktop compositor draws this material.
    pub(crate) fn system(self) -> bool {
        matches!(self, Self::Mica | Self::MicaAlt | Self::Acrylic)
    }

    /// The `DWMWA_SYSTEMBACKDROP_TYPE` value for a system material.
    pub(crate) fn dwm_type(self) -> Option<u32> {
        match self {
            Self::Mica => Some(2),
            Self::Acrylic => Some(3),
            Self::MicaAlt => Some(4),
            Self::Solid | Self::Shader => None,
        }
    }
}

/// A decoded `backdrop` attribute.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Backdrop {
    pub(crate) material: Material,
    /// The packaged `.cso` asset of a `Shader` backdrop.
    pub(crate) shader: String,
    /// The `name=value` lines of a `Shader` backdrop's constants.
    pub(crate) parameters: String,
}

impl Backdrop {
    pub(crate) fn parse(value: &str) -> Result<Self> {
        let material = match value {
            "" | "solid" => Material::Solid,
            "mica" => Material::Mica,
            "mica-alt" => Material::MicaAlt,
            "acrylic" => Material::Acrylic,
            _ => {
                let Some(rest) = value.strip_prefix("shader\n") else {
                    return Err(format!("unknown window backdrop {value:?}"));
                };
                let (shader, parameters) = rest.split_once('\n').unwrap_or((rest, ""));
                if shader.is_empty() {
                    return Err("a shader backdrop needs a packaged .cso asset".into());
                }
                crate::shader::bytecode::parameters(parameters)?;
                return Ok(Self {
                    material: Material::Shader,
                    shader: shader.into(),
                    parameters: parameters.into(),
                });
            }
        };
        Ok(Self {
            material,
            ..Self::default()
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_each_material_and_rejects_malformed_words() {
        for (word, material) in [
            ("", Material::Solid),
            ("solid", Material::Solid),
            ("mica", Material::Mica),
            ("mica-alt", Material::MicaAlt),
            ("acrylic", Material::Acrylic),
        ] {
            assert_eq!(Backdrop::parse(word).unwrap().material, material, "{word}");
        }
        let bare = Backdrop::parse("shader\nassets/glow.cso").unwrap();
        assert_eq!(bare.material, Material::Shader);
        assert_eq!(bare.shader, "assets/glow.cso");
        assert_eq!(bare.parameters, "");
        let tuned = Backdrop::parse("shader\nglow.cso\nhue=0.5\nstrength=2").unwrap();
        assert_eq!(tuned.shader, "glow.cso");
        assert_eq!(tuned.parameters, "hue=0.5\nstrength=2");
        for bad in [
            "glass",
            "shader",
            "shader\n",
            "shader\nglow.cso\nhue",
            "shader\nglow.cso\nhue=NaN",
            "shader\nglow.cso\nhue=1\nhue=2",
        ] {
            assert!(Backdrop::parse(bad).is_err(), "{bad:?}");
        }
        assert_eq!(Material::Mica.dwm_type(), Some(2));
        assert_eq!(Material::Acrylic.dwm_type(), Some(3));
        assert_eq!(Material::MicaAlt.dwm_type(), Some(4));
        assert!(Material::Shader.dwm_type().is_none() && !Material::Shader.system());
    }
}
