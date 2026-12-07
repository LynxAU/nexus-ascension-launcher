using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace NexusAscension.Launcher.Gamepad.Platforms.Windows;

/// <summary>
/// Windows focus/cursor detector (<c>GetForegroundWindow</c> + <c>GetCursorInfo(CURSOR_SHOWING)</c>)
/// and input injector (<c>SendInput</c>) with zero DLL injection or memory reading.
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class WindowsInputPlatform : IGameWindowMonitor, IInputSink
{
    const uint INPUT_MOUSE = 0;
    const uint INPUT_KEYBOARD = 1;

    const uint MOUSEEVENTF_MOVE = 0x0001;
    const uint MOUSEEVENTF_LEFTDOWN = 0x0002;
    const uint MOUSEEVENTF_LEFTUP = 0x0004;
    const uint MOUSEEVENTF_RIGHTDOWN = 0x0008;
    const uint MOUSEEVENTF_RIGHTUP = 0x0010;
    const uint MOUSEEVENTF_MIDDLEDOWN = 0x0020;
    const uint MOUSEEVENTF_MIDDLEUP = 0x0040;
    const uint MOUSEEVENTF_WHEEL = 0x0800;

    const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    const uint KEYEVENTF_KEYUP = 0x0002;
    const uint MAPVK_VK_TO_VSC = 0;
    const int CURSOR_SHOWING = 0x00000001;

    readonly Dictionary<uint, bool> _wildStarPidCache = new();
    readonly HashSet<VirtualKey> _heldKeys = [];
    readonly HashSet<MouseButton> _heldMouse = [];

    internal static int NativeInputStructSize => Marshal.SizeOf<INPUT>();

    public GameFocusState Query(int? gameProcessId)
    {
        IntPtr hwnd = GetForegroundWindow();
        if (hwnd == IntPtr.Zero)
            return new GameFocusState(false, false);

        _ = GetWindowThreadProcessId(hwnd, out uint pid);
        if (pid == 0)
            return new GameFocusState(false, false);

        bool isGame = (gameProcessId is { } target && pid == (uint)target) || IsWildStarProcess(pid);
        if (!isGame)
            return new GameFocusState(false, false);

        var ci = new CURSORINFO { cbSize = Marshal.SizeOf<CURSORINFO>() };
        bool cursorVisible = GetCursorInfo(ref ci) && (ci.flags & CURSOR_SHOWING) != 0;
        return new GameFocusState(true, cursorVisible);
    }

    bool IsWildStarProcess(uint pid)
    {
        if (_wildStarPidCache.TryGetValue(pid, out bool cached))
            return cached;

        if (_wildStarPidCache.Count > 64)
            _wildStarPidCache.Clear();

        bool match = false;
        try
        {
            using Process proc = Process.GetProcessById((int)pid);
            match = string.Equals(proc.ProcessName, "WildStar64", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            match = false;
        }
        _wildStarPidCache[pid] = match;
        return match;
    }

    public void KeyDown(VirtualKey key)
    {
        if (_heldKeys.Add(key))
            SendKey(key, down: true);
    }

    public void KeyUp(VirtualKey key)
    {
        if (_heldKeys.Remove(key))
            SendKey(key, down: false);
    }

    public void MouseMove(int dx, int dy)
    {
        if (dx == 0 && dy == 0)
            return;

        INPUT input = new()
        {
            type = INPUT_MOUSE,
            u = new INPUTUNION
            {
                mi = new MOUSEINPUT { dx = dx, dy = dy, dwFlags = MOUSEEVENTF_MOVE },
            },
        };
        _ = SendInput(1, [input], Marshal.SizeOf<INPUT>());
    }

    public void MouseDown(MouseButton button)
    {
        if (!_heldMouse.Add(button))
            return;
        uint flags = button switch
        {
            MouseButton.Left => MOUSEEVENTF_LEFTDOWN,
            MouseButton.Right => MOUSEEVENTF_RIGHTDOWN,
            _ => MOUSEEVENTF_MIDDLEDOWN,
        };
        SendMouseFlags(flags, 0);
    }

    public void MouseUp(MouseButton button)
    {
        if (!_heldMouse.Remove(button))
            return;
        uint flags = button switch
        {
            MouseButton.Left => MOUSEEVENTF_LEFTUP,
            MouseButton.Right => MOUSEEVENTF_RIGHTUP,
            _ => MOUSEEVENTF_MIDDLEUP,
        };
        SendMouseFlags(flags, 0);
    }

    public void MouseWheel(int delta)
    {
        if (delta == 0)
            return;
        SendMouseFlags(MOUSEEVENTF_WHEEL, delta);
    }

    public void ReleaseAll()
    {
        if (_heldKeys.Count == 0 && _heldMouse.Count == 0)
            return;

        var inputs = new List<INPUT>(_heldKeys.Count + _heldMouse.Count);
        foreach (VirtualKey key in _heldKeys)
            inputs.Add(CreateKeyInput(key, down: false));
        _heldKeys.Clear();

        foreach (MouseButton btn in _heldMouse)
        {
            uint flags = btn switch
            {
                MouseButton.Left => MOUSEEVENTF_LEFTUP,
                MouseButton.Right => MOUSEEVENTF_RIGHTUP,
                _ => MOUSEEVENTF_MIDDLEUP,
            };
            inputs.Add(new INPUT
            {
                type = INPUT_MOUSE,
                u = new INPUTUNION { mi = new MOUSEINPUT { dwFlags = flags } },
            });
        }
        _heldMouse.Clear();

        if (inputs.Count > 0)
        {
            INPUT[] arr = [.. inputs];
            _ = SendInput((uint)arr.Length, arr, Marshal.SizeOf<INPUT>());
        }
    }

    static void SendKey(VirtualKey key, bool down)
    {
        INPUT input = CreateKeyInput(key, down);
        _ = SendInput(1, [input], Marshal.SizeOf<INPUT>());
    }

    static INPUT CreateKeyInput(VirtualKey key, bool down)
    {
        ushort vk = (ushort)key;
        ushort scan = (ushort)MapVirtualKeyW(vk, MAPVK_VK_TO_VSC);
        uint flags = down ? 0u : KEYEVENTF_KEYUP;
        if (IsExtendedKey(key))
            flags |= KEYEVENTF_EXTENDEDKEY;

        return new INPUT
        {
            type = INPUT_KEYBOARD,
            u = new INPUTUNION
            {
                ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = flags },
            },
        };
    }

    static bool IsExtendedKey(VirtualKey key) => key is
        VirtualKey.NumLock or VirtualKey.Up or VirtualKey.Down or VirtualKey.Left or VirtualKey.Right;

    static void SendMouseFlags(uint flags, int mouseData)
    {
        INPUT input = new()
        {
            type = INPUT_MOUSE,
            u = new INPUTUNION
            {
                mi = new MOUSEINPUT { dwFlags = flags, mouseData = mouseData },
            },
        };
        _ = SendInput(1, [input], Marshal.SizeOf<INPUT>());
    }

    public void Dispose() => ReleaseAll();

    [DllImport("user32.dll")]
    static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool GetCursorInfo(ref CURSORINFO pci);

    [DllImport("user32.dll")]
    static extern uint MapVirtualKeyW(uint uCode, uint uMapType);

    [DllImport("user32.dll", SetLastError = true)]
    static extern uint SendInput(uint nInputs, [In] INPUT[] pInputs, int cbSize);

    [StructLayout(LayoutKind.Sequential)]
    struct POINT
    {
        public int x;
        public int y;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct CURSORINFO
    {
        public int cbSize;
        public int flags;
        public IntPtr hCursor;
        public POINT ptScreenPos;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct INPUT
    {
        public uint type;
        public INPUTUNION u;
    }

    [StructLayout(LayoutKind.Explicit)]
    internal struct INPUTUNION
    {
        [FieldOffset(0)] public MOUSEINPUT mi;
        [FieldOffset(0)] public KEYBDINPUT ki;
        [FieldOffset(0)] public HARDWAREINPUT hi;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct MOUSEINPUT
    {
        public int dx;
        public int dy;
        public int mouseData;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct KEYBDINPUT
    {
        public ushort wVk;
        public ushort wScan;
        public uint dwFlags;
        public uint time;
        public IntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct HARDWAREINPUT
    {
        public uint uMsg;
        public ushort wParamL;
        public ushort wParamH;
    }
}

internal static class WindowsInputLayout
{
    internal static int InputStructBytes
    {
        get
        {
#pragma warning disable CA1416
            return Marshal.SizeOf<WindowsInputPlatform.INPUT>();
#pragma warning restore CA1416
        }
    }
}
