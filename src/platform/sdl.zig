//! The platform layer's single view of SDL3: zsdl's bindings plus the few
//! SDL3 functions zsdl does not bind yet (drop each once zsdl has it).
//! Only `platform/` imports this.

const zsdl3 = @import("zsdl3");

pub const Window = zsdl3.Window;
pub const Renderer = zsdl3.Renderer;
pub const Event = zsdl3.Event;
pub const init = zsdl3.init;
pub const quit = zsdl3.quit;
pub const setHint = zsdl3.setHint;
pub const getError = zsdl3.getError;
pub const createWindow = zsdl3.createWindow;
pub const destroyWindow = zsdl3.destroyWindow;
pub const getWindowSize = zsdl3.getWindowSize;
pub const getWindowSizeInPixels = zsdl3.getWindowSizeInPixels;
pub const getCurrentVideoDriver = zsdl3.getCurrentVideoDriver;
pub const createRenderer = zsdl3.createRenderer;
pub const destroyRenderer = zsdl3.destroyRenderer;
pub const renderClear = zsdl3.renderClear;
pub const renderPresent = zsdl3.renderPresent;
pub const pollEvent = zsdl3.pollEvent;
pub const delay = zsdl3.delay;

/// Content scale the user expects for this window (2.0 = 200%); 0 on
/// failure. Main thread only.
pub extern fn SDL_GetWindowDisplayScale(window: *Window) f32;
