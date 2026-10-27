//! The platform layer's single view of SDL3: the zig-sdl3 bindings it uses.
//! Only `platform/` imports this; missing bindings go into the zig-sdl3 fork.

const c = @import("sdl3");

pub const Window = c.Window;
pub const Renderer = c.Renderer;
pub const Event = c.Event;
pub const init = c.init;
pub const quit = c.quit;
pub const setHint = c.setHint;
pub const getError = c.getError;
pub const createWindow = c.createWindow;
pub const destroyWindow = c.destroyWindow;
pub const getWindowSize = c.getWindowSize;
pub const getWindowSizeInPixels = c.getWindowSizeInPixels;
pub const getCurrentVideoDriver = c.getCurrentVideoDriver;
pub const getWindowDisplayScale = c.getWindowDisplayScale;
pub const createRenderer = c.createRenderer;
pub const destroyRenderer = c.destroyRenderer;
pub const renderClear = c.renderClear;
pub const renderPresent = c.renderPresent;
pub const pollEvent = c.pollEvent;
pub const delay = c.delay;
