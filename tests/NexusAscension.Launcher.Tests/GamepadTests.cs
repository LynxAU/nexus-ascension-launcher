using System.Buffers.Binary;
using System.Xml.Linq;
using NexusAscension.Launcher.Core;
using NexusAscension.Launcher.Gamepad;
using NexusAscension.Launcher.Gamepad.Platforms.Linux;
using NexusAscension.Launcher.Gamepad.Platforms.Windows;
using NexusAscension.Launcher.ViewModels;

namespace NexusAscension.Launcher.Tests;

public class GamepadTests
{
    static readonly GameFocusState CameraFocus = new(IsGameForeground: true, IsCursorVisible: false);
    static readonly GameFocusState MenuFocus = new(IsGameForeground: true, IsCursorVisible: true);
    static readonly GameFocusState Unfocused = new(IsGameForeground: false, IsCursorVisible: false);

    sealed class RecordingSink : IInputSink
    {
        public readonly HashSet<VirtualKey> HeldKeys = [];
        public readonly HashSet<MouseButton> HeldMouse = [];
        public readonly List<string> Events = [];
        public int ReleaseAllCount { get; private set; }
        public int TotalMouseDx { get; private set; }
        public int TotalMouseDy { get; private set; }
        public readonly List<int> WheelDeltas = [];

        public void KeyDown(VirtualKey key)
        {
            HeldKeys.Add(key);
            Events.Add($"+K:{key}");
        }

        public void KeyUp(VirtualKey key)
        {
            HeldKeys.Remove(key);
            Events.Add($"-K:{key}");
        }

        public void MouseMove(int dx, int dy)
        {
            TotalMouseDx += dx;
            TotalMouseDy += dy;
            Events.Add($"MM:{dx},{dy}");
        }

        public void MouseDown(MouseButton button)
        {
            HeldMouse.Add(button);
            Events.Add($"+M:{button}");
        }

        public void MouseUp(MouseButton button)
        {
            HeldMouse.Remove(button);
            Events.Add($"-M:{button}");
        }

        public void MouseWheel(int delta)
        {
            WheelDeltas.Add(delta);
            Events.Add($"MW:{delta}");
        }

        public void ReleaseAll()
        {
            ReleaseAllCount++;
            HeldKeys.Clear();
            HeldMouse.Clear();
            Events.Add("RELEASE_ALL");
        }

        public void Dispose() { }
    }

    static GamepadState StickState(
        GamepadButtons buttons = GamepadButtons.None,
        float lx = 0, float ly = 0,
        float rx = 0, float ry = 0,
        float lt = 0, float rt = 0,
        bool connected = true) =>
        new(connected, buttons, lx, ly, rx, ry, lt, rt);

    static void StepMs(GamepadTranslator t, GamepadState s, GameFocusState f, GamepadConfig c, RecordingSink sink, int totalMs, int stepMs = 4)
    {
        for (int elapsed = 0; elapsed < totalMs; elapsed += stepMs)
            t.Update(s, f, c, TimeSpan.FromMilliseconds(stepMs), sink);
    }

    [Fact]
    public void ControllerDetector_Identifies_Xbox_PlayStation_Nintendo_And_SteamDeck()
    {
        var ds = ControllerDetector.Detect(0x054C, 0x0CE6, "Wireless Controller", "WinMM HID");
        Assert.Equal("DualSense Wireless Controller", ds.Name);
        Assert.Equal(GamepadGlyphs.PlayStation, ds.DetectedGlyphs);

        var edge = ControllerDetector.Detect(0x054C, 0x0DF2, null, "SDL2");
        Assert.Equal("DualSense Edge Wireless Controller", edge.Name);
        Assert.Equal(GamepadGlyphs.PlayStation, edge.DetectedGlyphs);

        var ds4 = ControllerDetector.Detect(0x054C, 0x09CC, null, "WinMM HID");
        Assert.Equal("DualShock 4 Wireless Controller", ds4.Name);
        Assert.Equal(GamepadGlyphs.PlayStation, ds4.DetectedGlyphs);

        var sw = ControllerDetector.Detect(0x057E, 0x2009, "Pro Controller", "SDL2");
        Assert.Equal("Switch Pro Controller", sw.Name);
        Assert.Equal(GamepadGlyphs.Nintendo, sw.DetectedGlyphs);

        var deck = ControllerDetector.Detect(0x28DE, 0x1205, null, "SDL2");
        Assert.Equal("Steam Deck Controller", deck.Name);
        Assert.Equal(GamepadGlyphs.Xbox, deck.DetectedGlyphs);

        var xb = ControllerDetector.Detect(0x045E, 0x0B13, "Xbox Series X", "XInput");
        Assert.Equal(GamepadGlyphs.Xbox, xb.DetectedGlyphs);

        var nameOnlyPs = ControllerDetector.Detect(0, 0, "PS5 Controller", "HID");
        Assert.Equal(GamepadGlyphs.PlayStation, nameOnlyPs.DetectedGlyphs);

        var nameOnlyNin = ControllerDetector.Detect(0, 0, "Nintendo Switch Pro Controller", "HID");
        Assert.Equal(GamepadGlyphs.Nintendo, nameOnlyNin.DetectedGlyphs);
    }

    [Fact]
    public void StickMath_Deadzone_CameraCurve_Movement_And_Accumulator()
    {
        // Radial deadzone zeroes tiny jitter and clamps diagonal to unit circle.
        var (zx, zy, zmag) = StickMath.ApplyRadialDeadzone(0.08f, -0.05f, 0.14f);
        Assert.Equal((0f, 0f, 0f), (zx, zy, zmag));

        var (dx, dy, dmag) = StickMath.ApplyRadialDeadzone(1f, 1f, 0.14f);
        Assert.InRange(dmag, 0.999f, 1.001f);
        Assert.InRange(MathF.Sqrt(dx * dx + dy * dy), 0.999f, 1.001f);

        // Camera delta: +ry pitches camera up (negative mouse dy unless inverted).
        var (cx, cy) = StickMath.ComputeCameraDelta(0.5f, 0.8f, 0.12f, 1.0, 1.0, invertY: false, 0.016);
        Assert.True(cx > 0);
        Assert.True(cy < 0);
        var (_, cyInv) = StickMath.ComputeCameraDelta(0.5f, 0.8f, 0.12f, 1.0, 1.0, invertY: true, 0.016);
        Assert.True(cyInv > 0);

        // Outer-ring sprint hysteresis.
        var m0 = StickMath.EvaluateMovement(0f, 0.6f, 0.14f, outerRingSprint: true, wasSprinting: false);
        Assert.True(m0.w && !m0.sprint);
        var m1 = StickMath.EvaluateMovement(0f, 0.99f, 0.14f, outerRingSprint: true, wasSprinting: false);
        Assert.True(m1.w && m1.sprint);
        // Slightly pulled back (raw 0.90 -> scaled ~0.884 >= 0.84) keeps sprinting due to hysteresis.
        var m2 = StickMath.EvaluateMovement(0f, 0.90f, 0.14f, outerRingSprint: true, wasSprinting: true);
        Assert.True(m2.w && m2.sprint);
        // Below 0.84 exits sprint.
        var m3 = StickMath.EvaluateMovement(0f, 0.70f, 0.14f, outerRingSprint: true, wasSprinting: true);
        Assert.True(m3.w && !m3.sprint);

        // Sub-pixel accumulator carries fractional remainders across frames.
        var acc = new StickMath.SubPixelAccumulator();
        Assert.Equal((0, 0), acc.Accumulate(0.4, -0.4));
        Assert.Equal((0, 0), acc.Accumulate(0.4, -0.4));
        Assert.Equal((1, -1), acc.Accumulate(0.4, -0.4));
        acc.Reset();
        Assert.Equal((0, 0), acc.Accumulate(0.5, 0.5));
    }

    [Fact]
    public void CameraMode_Triggers_Chords_Latching_Core_And_Targeting_Work()
    {
        var t = new GamepadTranslator();
        var sink = new RecordingSink();
        var cfg = new GamepadConfig { Enabled = true };

        // RT + X/Y/B/A -> D1..D4; releasing RT while X still held keeps D1 held without triggering Interact F!
        t.Update(StickState(GamepadButtons.X, rt: 0.8f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.D1, sink.HeldKeys);
        Assert.DoesNotContain(VirtualKey.F, sink.HeldKeys);

        t.Update(StickState(GamepadButtons.X, rt: 0f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.D1, sink.HeldKeys);
        Assert.DoesNotContain(VirtualKey.F, sink.HeldKeys);

        t.Update(StickState(GamepadButtons.None, rt: 0f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.DoesNotContain(VirtualKey.D1, sink.HeldKeys);

        // LT + Y/B/A -> D6/D7/D8
        t.Update(StickState(GamepadButtons.Y, lt: 0.9f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.D6, sink.HeldKeys);
        t.Update(StickState(GamepadButtons.None, lt: 0f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);

        // D-Pad core: Innate (R) holds & after 450 ms also opens Stance Flyout (F20).
        sink.Events.Clear();
        t.Update(StickState(GamepadButtons.DPadUp), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.R, sink.HeldKeys);
        Assert.DoesNotContain("+K:F20", sink.Events);
        StepMs(t, StickState(GamepadButtons.DPadUp), CameraFocus, cfg, sink, 460);
        Assert.Contains("+K:F20", sink.Events);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);

        // RB tap (< 350 ms) fires Tab; RB hold (>= 350 ms) fires F19 without Tab.
        sink.Events.Clear();
        StepMs(t, StickState(GamepadButtons.RightShoulder), CameraFocus, cfg, sink, 80);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains("+K:Tab", sink.Events);
        Assert.DoesNotContain("+K:F19", sink.Events);

        sink.Events.Clear();
        StepMs(t, StickState(GamepadButtons.RightShoulder), CameraFocus, cfg, sink, 360);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains("+K:F19", sink.Events);
        Assert.DoesNotContain("+K:Tab", sink.Events);

        // LB tap -> LeftCtrl + Tab; LB hold -> F1.
        sink.Events.Clear();
        StepMs(t, StickState(GamepadButtons.LeftShoulder), CameraFocus, cfg, sink, 60);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains("+K:LeftCtrl", sink.Events);
        Assert.Contains("+K:Tab", sink.Events);

        sink.Events.Clear();
        StepMs(t, StickState(GamepadButtons.LeftShoulder), CameraFocus, cfg, sink, 360);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains("+K:F1", sink.Events);

        // LT + DLeft / DRight -> camera zoom wheel.
        sink.WheelDeltas.Clear();
        t.Update(StickState(GamepadButtons.DPadLeft, lt: 0.9f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        t.Update(StickState(GamepadButtons.DPadRight, lt: 0.9f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Equal([-120, 120], sink.WheelDeltas);

        // L3 -> NumLock; View -> M.
        sink.Events.Clear();
        t.Update(StickState(GamepadButtons.LeftStick | GamepadButtons.View), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        StepMs(t, StickState(GamepadButtons.None), CameraFocus, cfg, sink, 28);
        Assert.Contains("+K:NumLock", sink.Events);
        Assert.Contains("+K:M", sink.Events);
    }

    [Fact]
    public void SmartDoubleTapDash_Works_Neutral_And_WhileMoving()
    {
        var t = new GamepadTranslator();
        var sink = new RecordingSink();
        var cfg = new GamepadConfig { Enabled = true };

        // Neutral B dash -> pulses S down (0..22), up (22..40), down (40..62), then up.
        sink.Events.Clear();
        t.Update(StickState(GamepadButtons.B), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.S, sink.HeldKeys);

        StepMs(t, StickState(GamepadButtons.None), CameraFocus, cfg, sink, 70, stepMs: 2);
        Assert.DoesNotContain(VirtualKey.S, sink.HeldKeys);
        Assert.Equal(2, sink.Events.Count(e => e == "+K:S"));
        Assert.Equal(2, sink.Events.Count(e => e == "-K:S"));

        // Moving forward (W held) -> B drops W briefly then double-taps W and restores W!
        t.Update(StickState(GamepadButtons.None, ly: 0.8f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.W, sink.HeldKeys);

        sink.Events.Clear();
        t.Update(StickState(GamepadButtons.B, ly: 0.8f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.DoesNotContain(VirtualKey.W, sink.HeldKeys);

        StepMs(t, StickState(GamepadButtons.None, ly: 0.8f), CameraFocus, cfg, sink, 70, stepMs: 2);
        Assert.Contains(VirtualKey.W, sink.HeldKeys);
        Assert.Contains("-K:W", sink.Events);
        Assert.Contains("+K:W", sink.Events);
    }

    [Fact]
    public void CursorDebounce_Switches_To_MenuMode_And_Releases_Held_Movement()
    {
        var t = new GamepadTranslator();
        var sink = new RecordingSink();
        var cfg = new GamepadConfig { Enabled = true };

        // Start in Camera Mode moving forward.
        t.Update(StickState(GamepadButtons.None, ly: 0.8f), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.False(t.IsMenuMode);
        Assert.Contains(VirtualKey.W, sink.HeldKeys);

        // Brief 20ms cursor flicker does NOT flip to Menu Mode yet.
        StepMs(t, StickState(GamepadButtons.None, ly: 0.8f), MenuFocus, cfg, sink, 20, stepMs: 10);
        Assert.False(t.IsMenuMode);
        Assert.Contains(VirtualKey.W, sink.HeldKeys);

        // Sustained >= 60ms cursor visible switches to Menu Mode and releases W cleanly.
        StepMs(t, StickState(GamepadButtons.None, ly: 0.8f), MenuFocus, cfg, sink, 60, stepMs: 10);
        Assert.True(t.IsMenuMode);
        Assert.DoesNotContain(VirtualKey.W, sink.HeldKeys);

        // Menu Mode: D-Pad Up -> F13 + repeat after 320 ms; A -> Left mouse held; X -> Right mouse held; R3 hold -> F21.
        sink.Events.Clear();
        t.Update(StickState(GamepadButtons.DPadUp | GamepadButtons.A | GamepadButtons.X, rx: 0.8f), MenuFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(MouseButton.Left, sink.HeldMouse);
        Assert.Contains(MouseButton.Right, sink.HeldMouse);
        Assert.Contains("+K:F13", sink.Events);
        Assert.True(sink.TotalMouseDx > 0);

        sink.Events.Clear();
        StepMs(t, StickState(GamepadButtons.DPadUp), MenuFocus, cfg, sink, 460, stepMs: 20);
        Assert.DoesNotContain(MouseButton.Left, sink.HeldMouse);
        Assert.True(sink.Events.Count(e => e == "+K:F13") >= 1);

        // Alt-Tab / losing focus releases everything immediately.
        t.Update(StickState(GamepadButtons.A), Unfocused, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Empty(sink.HeldKeys);
        Assert.Empty(sink.HeldMouse);
        Assert.True(sink.ReleaseAllCount >= 1);
    }

    [Fact]
    public void EsoPreset_BarSwap_And_CustomOverride_Work()
    {
        var t = new GamepadTranslator();
        var sink = new RecordingSink();
        var cfg = new GamepadConfig { Enabled = true, Preset = GamepadPresets.Eso };

        // Front bar: X/Y/B/RB -> D1..D4.
        t.Update(StickState(GamepadButtons.X), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.D1, sink.HeldKeys);
        t.Update(StickState(GamepadButtons.None), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);

        // Swap to Back bar via DLeft -> X now fires D5.
        t.Update(StickState(GamepadButtons.DPadLeft), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.True(t.IsEsoBackBar);
        t.Update(StickState(GamepadButtons.X), CameraFocus, cfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.D5, sink.HeldKeys);
        Assert.DoesNotContain(VirtualKey.D1, sink.HeldKeys);

        // Custom override: rebind interact from F on X -> Y button.
        t.Reset(sink);
        var customCfg = new GamepadConfig
        {
            Enabled = true,
            Preset = GamepadPresets.Custom,
            CustomBindings = new Dictionary<string, string> { ["interact"] = "Y" },
        };
        t.Update(StickState(GamepadButtons.Y), CameraFocus, customCfg, TimeSpan.FromMilliseconds(4), sink);
        Assert.Contains(VirtualKey.F, sink.HeldKeys);
    }

    [Fact]
    public void LinuxJsEventParser_Decodes_Xbox_And_Sony_Packets()
    {
        static byte[] MakePacket(short value, byte type, byte number)
        {
            byte[] buf = new byte[8];
            BinaryPrimitives.WriteInt16LittleEndian(buf.AsSpan(4, 2), value);
            buf[6] = type;
            buf[7] = number;
            return buf;
        }

        var sony = ControllerDetector.Detect(0x054C, 0x0CE6, "DualSense", "Linux js");
        var parser = new LinuxJsEventParser(sony);
        parser.Feed(MakePacket(1, 0x01 | 0x80, 3));      // Sony button 3 = Square = canonical X
        parser.Feed(MakePacket(1, 0x01, 4));             // Sony L1 = LB
        parser.Feed(MakePacket(-32768, 0x02, 1));        // LeftY full up -> inverted +1
        parser.Feed(MakePacket(32767, 0x02, 5));         // RT trigger axis full pressed -> 1.0
        parser.Feed(MakePacket(-32767, 0x02, 7));        // DPad Y up

        GamepadState snap = parser.Snapshot();
        Assert.True(snap.Connected);
        Assert.True(snap.Has(GamepadButtons.X));
        Assert.True(snap.Has(GamepadButtons.LeftShoulder));
        Assert.True(snap.Has(GamepadButtons.DPadUp));
        Assert.InRange(snap.LeftY, 0.99f, 1.0f);
        Assert.InRange(snap.RightTrigger, 0.99f, 1.0f);
    }

    [Fact]
    public void Config_And_LuaGenerator_RoundTrip_Clamps_And_Formats_Safely()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("home"));
        var store = new ConfigStore(home);

        var cfg = new LauncherConfig();
        cfg.Gamepad.Enabled = true;
        cfg.Gamepad.GlyphStyle = "PlayStation";
        cfg.Gamepad.Preset = "eso";
        cfg.Gamepad.CameraSensitivityX = 99.0; // clamped down
        cfg.Gamepad.MenuCursorSpeed = 50.0;    // clamped up
        cfg.Gamepad.CustomBindings["interact"] = "LT+Y";
        store.Save(cfg);

        LauncherConfig loaded = store.Load();
        Assert.True(loaded.Gamepad.Enabled);
        Assert.Equal(GamepadGlyphs.PlayStation, loaded.Gamepad.GlyphStyle);
        Assert.Equal(GamepadPresets.Eso, loaded.Gamepad.Preset);
        Assert.Equal(3.0, loaded.Gamepad.CameraSensitivityX);
        Assert.Equal(250.0, loaded.Gamepad.MenuCursorSpeed);

        Assert.Equal("L2+TR", GamepadBindings.FormatChord(GamepadGlyphs.PlayStation, "LT+Y"));
        Assert.Equal("ZL+X", GamepadBindings.FormatChord(GamepadGlyphs.Nintendo, "LT+Y"));
        Assert.Equal("LT+Y", GamepadBindings.FormatChord(GamepadGlyphs.Xbox, "LT+Y"));

        loaded.Gamepad.GlyphStyle = GamepadGlyphs.Auto;
        string lua = GamepadSettingsLua.Render(loaded.Gamepad, GamepadGlyphs.PlayStation);
        Assert.Contains("enabled = true", lua);
        Assert.Contains("glyphs = \"playstation\"", lua);
        Assert.Contains("interact = \"LT+Y\"", lua);
        Assert.DoesNotContain('~', lua);
        Assert.DoesNotContain('`', lua);
    }

    [Fact]
    public void OptIn_Addon_Lifecycle_Deploys_And_Restores_UserIni_Cleanly()
    {
        using var dir = new TempDir();
        string game = dir.Sub("WildStar");
        Directory.CreateDirectory(Path.Combine(game, "Client64"));
        File.WriteAllText(Path.Combine(game, "Client64", "WildStar64.exe"), "");
        File.WriteAllText(Path.Combine(game, GameInstall.ShimExe), "");

        string prefix = dir.Sub("prefix");
        string roaming = Path.Combine(prefix, "drive_c", "users", "tester", "AppData", "Roaming");
        Directory.CreateDirectory(roaming);
        string appDataAddons = Path.Combine(roaming, "NCSOFT", "WildStar", "Addons");

        string ini = Path.Combine(dir.Path, "User.ini");
        File.WriteAllText(ini, "login.account=test\nplayer.mouseLookWhileIdle=true\nplayer.mouseLookWhileCombat=true\n");

        var cfg = new LauncherConfig { GamePath = game, WinePrefix = prefix };
        var svc = new GameLauncherService(cfg) { UserIniPathsOverride = [ini] };

        // 1. Default disabled: deploys AutoEnter & NexusBugReport, skips NexusGamepad, and leaves User.ini untouched!
        var r1 = svc.DeployAddons(GamepadGlyphs.PlayStation);
        Assert.Null(r1.Warning);
        Assert.True(Directory.Exists(Path.Combine(game, "Addons", "AutoEnter")));
        Assert.True(Directory.Exists(Path.Combine(appDataAddons, "AutoEnter")));
        Assert.False(Directory.Exists(Path.Combine(game, "Addons", "NexusGamepad")));
        Assert.False(Directory.Exists(Path.Combine(appDataAddons, "NexusGamepad")));
        Assert.Contains("player.mouseLookWhileIdle=true", File.ReadAllText(ini));

        // 2. Enable Controller Mode -> deploys NexusGamepad + rendered NexusGamepadSettings.lua to game & AppData dirs.
        cfg.Gamepad.Enabled = true;
        cfg.Gamepad.GlyphStyle = GamepadGlyphs.Auto;
        var r2 = svc.DeployAddons(GamepadGlyphs.PlayStation);
        Assert.Null(r2.Warning);
        string gpDir = Path.Combine(game, "Addons", "NexusGamepad");
        string appDataGpDir = Path.Combine(appDataAddons, "NexusGamepad");
        Assert.True(Directory.Exists(gpDir));
        Assert.True(Directory.Exists(appDataGpDir));
        Assert.Contains("glyphs = \"playstation\"", File.ReadAllText(Path.Combine(gpDir, "NexusGamepadSettings.lua")));
        Assert.Contains("glyphs = \"playstation\"", File.ReadAllText(Path.Combine(appDataGpDir, "NexusGamepadSettings.lua")));

        // 3. Disable Controller Mode -> deletes Addons/NexusGamepad from both locations and restores mouselook CVars to false!
        cfg.Gamepad.Enabled = false;
        var r3 = svc.DeployAddons();
        Assert.Null(r3.Warning);
        Assert.False(Directory.Exists(gpDir));
        Assert.False(Directory.Exists(appDataGpDir));
        string restoredIni = File.ReadAllText(ini);
        Assert.Contains("player.mouseLookWhileIdle=false", restoredIni);
        Assert.Contains("player.mouseLookWhileMoving=false", restoredIni);
        Assert.Contains("player.mouseLookWhileCombat=false", restoredIni);
        Assert.Contains("player.mouseLookWhilePositionalAOESpell=false", restoredIni);
        Assert.Contains("login.account=test", restoredIni);
    }

    [Fact]
    public void NexusGamepad_Addon_Is_Complete_WellFormed_And_Safe()
    {
        string? addonsRoot = null;
        for (string? d = AppContext.BaseDirectory; d is not null; d = Path.GetDirectoryName(d))
        {
            if (Directory.Exists(Path.Combine(d, "addons", "NexusGamepad")))
            {
                addonsRoot = Path.Combine(d, "addons");
                break;
            }
        }
        Assert.NotNull(addonsRoot);
        string dir = Path.Combine(addonsRoot!, "NexusGamepad");

        foreach (string file in new[] { "toc.xml", "NexusGamepadSettings.lua", "NexusGamepad.lua", "NexusGamepad.xml" })
        {
            string full = Path.Combine(dir, file);
            Assert.True(File.Exists(full), file);
            string text = File.ReadAllText(full);
            Assert.DoesNotContain('`', text);
            string withoutLuaNeq = file.EndsWith(".lua", StringComparison.OrdinalIgnoreCase) ? text.Replace("~=", "") : text;
            Assert.DoesNotContain('~', withoutLuaNeq);
        }

        string toc = File.ReadAllText(Path.Combine(dir, "toc.xml"));
        Assert.Contains("APIVersion=\"16\"", toc);
        Assert.Contains("Name=\"NexusGamepad\"", toc);
        Assert.Contains("NexusGamepadSettings.lua", toc);
        Assert.Contains("NexusGamepad.lua", toc);
        Assert.Contains("NexusGamepad.xml", toc);

        XDocument doc = XDocument.Load(Path.Combine(dir, "NexusGamepad.xml"));
        string xmlText = doc.ToString();
        Assert.Contains("ContentType=\"LASBar\" ContentId=\"8\"", xmlText);   // Gadget is LASBar 8
        Assert.Contains("ContentType=\"LASBar\" ContentId=\"9\"", xmlText);   // Path is LASBar 9
        Assert.Contains("ContentType=\"GCBar\" ContentId=\"2\"", xmlText);    // Class Innate is GCBar 2
        Assert.Contains("ContentType=\"GCBar\" ContentId=\"27\"", xmlText);   // Potion is GCBar 27
        Assert.Contains("ContentType=\"GCBar\" ContentId=\"8\"", xmlText);    // Vehicle Dismount is GCBar 8
        Assert.Contains("ContentType=\"RMSBar\" ContentId=\"0\"", xmlText);   // Vehicle Bar slots 0..5

        string lua = File.ReadAllText(Path.Combine(dir, "NexusGamepad.lua"));
        Assert.Contains("g_wndActionBarResources", lua);
        Assert.Contains("NexusGamepad_Toggle", lua);
    }

    [Fact]
    public void SettingsViewModel_Saves_And_Restores_Gamepad_Config()
    {
        using var dir = new TempDir();
        var home = new LauncherHome(dir.Sub("h"));
        var store = new ConfigStore(home);
        var cfg = new LauncherConfig();

        var vm = new SettingsViewModel(cfg, store, ServerProfiles.Local, null, "file", _ => Task.CompletedTask, null)
        {
            GamepadEnabled = true,
            CameraSensitivity = 1.6,
            InvertCameraY = true,
            OuterRingSprint = false,
        };
        vm.SelectedGlyphStyle = vm.GlyphStyles.First(g => g.Value == GamepadGlyphs.Nintendo);
        vm.SelectedPreset = vm.Presets.First(p => p.Value == GamepadPresets.Eso);

        vm.SaveCommand.Execute(null);

        LauncherConfig saved = store.Load();
        Assert.True(saved.Gamepad.Enabled);
        Assert.Equal(GamepadGlyphs.Nintendo, saved.Gamepad.GlyphStyle);
        Assert.Equal(GamepadPresets.Eso, saved.Gamepad.Preset);
        Assert.Equal(1.6, saved.Gamepad.CameraSensitivityX);
        Assert.True(saved.Gamepad.InvertCameraY);
        Assert.False(saved.Gamepad.OuterRingSprint);
    }

    [Fact]
    public void Windows_SendInput_Struct_Size_Matches_OS_ABI()
    {
        int expected = IntPtr.Size == 8 ? 40 : 28;
        Assert.Equal(expected, WindowsInputLayout.InputStructBytes);
    }
}
