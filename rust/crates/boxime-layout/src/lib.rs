//! Declarative Boxime keyboards, gesture geometry and color tokens.
//! Key widths and row insets are fractions of the full keyboard width.

pub mod bottom_row;
pub mod emojis;
pub mod gesture;
pub mod keyboards;
mod symbols;
pub mod theme;
pub mod viewport;

pub use bottom_row::*;
pub use boxime_core::{KeyInput, KeyboardKind, PunctuationMode};
pub use gesture::*;
pub use keyboards::*;
pub use theme::*;
pub use viewport::*;

#[cfg(test)]
mod tests;
