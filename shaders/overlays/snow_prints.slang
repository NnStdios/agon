// Has the snow on a surface show what was pressed into it (`snow_prints_on` in
// `snow.slang`), which costs too much to have where there is nothing.

import ousia_surface;

public struct SnowPrints : IOverlay
{
    public static void apply(SurfaceInput input, inout Surface surface)
    {
    }
};
