namespace NexusAscension.Launcher.Gamepad;

/// <summary>Deadzone math, nonlinear camera response curve, 8-way WASD movement with outer-ring sprint hysteresis, and sub-pixel accumulator.</summary>
public static class StickMath
{
    public const double DefaultBaseCameraSpeed = 1400.0;

    public static (float x, float y, float magnitude) ApplyRadialDeadzone(float x, float y, float deadzone)
    {
        float dz = Math.Clamp(deadzone, 0f, 0.90f);
        float rawMag = MathF.Sqrt(x * x + y * y);
        if (!float.IsFinite(rawMag) || rawMag <= dz || rawMag <= 1e-6f)
            return (0f, 0f, 0f);

        float scaled = Math.Clamp((rawMag - dz) / Math.Max(1e-4f, 1f - dz), 0f, 1f);
        float scale = scaled / rawMag;
        return (x * scale, y * scale, scaled);
    }

    public static (double dx, double dy) ComputeCameraDelta(
        float rx,
        float ry,
        float deadzone,
        double sensX,
        double sensY,
        bool invertY,
        double dtSeconds,
        double baseSpeed = DefaultBaseCameraSpeed)
    {
        if (dtSeconds <= 0)
            return (0, 0);

        var (nx, ny, mag) = ApplyRadialDeadzone(rx, ry, deadzone);
        if (mag <= 0f)
            return (0, 0);

        double curved = 0.35 * mag + 0.65 * Math.Pow(mag, 2.2);
        double gain = (curved / mag) * baseSpeed * dtSeconds;
        double dx = nx * gain * sensX;
        // Stick +Y is up; Win32/X11 mouse +Y is down, so invert unless InvertY is enabled.
        double dy = (invertY ? ny : -ny) * gain * sensY;
        return (dx, dy);
    }

    public static (bool w, bool s, bool a, bool d, bool sprint) EvaluateMovement(
        float lx,
        float ly,
        float deadzone,
        bool outerRingSprint,
        bool wasSprinting)
    {
        var (nx, ny, mag) = ApplyRadialDeadzone(lx, ly, deadzone);
        if (mag <= 0f)
            return (false, false, false, false, false);

        const float sectorThreshold = 0.35f;
        bool w = ny >= sectorThreshold;
        bool s = ny <= -sectorThreshold;
        bool d = nx >= sectorThreshold;
        bool a = nx <= -sectorThreshold;
        bool sprint = outerRingSprint && (w || s || a || d) && (wasSprinting ? mag >= 0.84f : mag >= 0.93f);
        return (w, s, a, d, sprint);
    }

    public struct SubPixelAccumulator
    {
        double _ax;
        double _ay;

        public (int ix, int iy) Accumulate(double dx, double dy)
        {
            _ax += dx;
            _ay += dy;
            int ix = (int)Math.Truncate(_ax);
            int iy = (int)Math.Truncate(_ay);
            _ax -= ix;
            _ay -= iy;
            return (ix, iy);
        }

        public void Reset()
        {
            _ax = 0;
            _ay = 0;
        }
    }
}
