//! Bounded OPC reader and strict WordprocessingML projection.
mod generate;
mod import_rich;
mod opc;
mod original;
mod projection_lists;
mod projection_metadata;

use std::{error::Error, fmt, path::Path};

pub use import_rich::RichImport;
pub use opc::{Package, MAX_PACKAGE};
pub use original::{Origin, Projection};

pub type Result<T> = std::result::Result<T, Box<dyn Error>>;
const W: &str = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
const R: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const WP: &str = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing";
const A: &str = "http://schemas.openxmlformats.org/drawingml/2006/main";
const PIC: &str = "http://schemas.openxmlformats.org/drawingml/2006/picture";

#[derive(Debug)]
struct Diagnostic(String);

impl fmt::Display for Diagnostic {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}
impl Error for Diagnostic {}

fn fail<T>(message: impl Into<String>) -> Result<T> {
    Err(Box::new(Diagnostic(message.into())))
}

pub fn generate(
    document: &can_format::Document<'_>,
    read_asset: impl Fn(&Path) -> Result<Vec<u8>>,
) -> Result<Vec<u8>> {
    generate::generate(document, read_asset)
}

pub fn generate_with_template(
    document: &can_format::Document<'_>,
    template_docx: Option<&[u8]>,
    read_asset: impl Fn(&Path) -> Result<Vec<u8>>,
) -> Result<Vec<u8>> {
    generate::generate_with_template(document, template_docx, read_asset)
}

fn push_xml(output: &mut String, text: &str) -> Result<()> {
    for ch in text.chars() {
        match ch {
            '&' => output.push_str("&amp;"),
            '<' => output.push_str("&lt;"),
            '>' => output.push_str("&gt;"),
            '"' => output.push_str("&quot;"),
            '\'' => output.push_str("&apos;"),
            '\t' => output.push_str("&#9;"),
            '\n' => output.push_str("&#10;"),
            '\r' => output.push_str("&#13;"),
            '\0'..='\u{1f}' | '\u{fffe}' | '\u{ffff}' => return fail("forbidden XML character"),
            _ => output.push(ch),
        }
    }
    Ok(())
}
