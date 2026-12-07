using System.Numerics;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Gamepad;

/// <summary>
/// Stateful 250 Hz controller-to-keyboard/mouse translator with focus gating, debounced Camera/Menu switching,
/// trigger-chord latching, radial movement + outer-ring sprint hysteresis, and non-blocking smart double-tap dash.
/// </summary>
public sealed class GamepadTranslator
{
    public const double CursorModeDebounceSeconds = 0.060;
    public const double TapPulseSeconds = 0.020;
    public const double HoldShortSeconds = 0.350;
    public const double HoldLongSeconds = 0.400;
    public const double FlyoutHoldSeconds = 0.450;
    public const double DPadRepeatDelaySeconds = 0.320;
    public const double DPadRepeatIntervalSeconds = 0.110;

    const float TriggerPressThreshold = 0.35f;
    const float TriggerReleaseThreshold = 0.25f;

    static readonly GamepadButtons[] PrimaryButtons =
    [
        GamepadButtons.A,
        GamepadButtons.B,
        GamepadButtons.X,
        GamepadButtons.Y,
        GamepadButtons.LeftShoulder,
        GamepadButtons.RightShoulder,
        GamepadButtons.LeftStick,
        GamepadButtons.RightStick,
        GamepadButtons.View,
        GamepadButtons.Menu,
        GamepadButtons.Touchpad,
        GamepadButtons.DPadUp,
        GamepadButtons.DPadDown,
        GamepadButtons.DPadLeft,
        GamepadButtons.DPadRight,
    ];

    static readonly (GamepadButtons Button, VirtualKey Key)[] MenuDPadNav =
    [
        (GamepadButtons.DPadUp, VirtualKey.F13),
        (GamepadButtons.DPadDown, VirtualKey.F14),
        (GamepadButtons.DPadLeft, VirtualKey.F15),
        (GamepadButtons.DPadRight, VirtualKey.F16),
    ];

    readonly HashSet<VirtualKey> _heldKeys = [];
    readonly HashSet<MouseButton> _heldMouse = [];
    readonly List<ActiveTap> _activeTaps = [];
    readonly Dictionary<GamepadButtons, LatchedAction> _latched = new();
    readonly Dictionary<GamepadButtons, double> _menuDPadRepeatTimers = new();
    readonly Dictionary<string, string> _customRuleCache = new(StringComparer.Ordinal);

    bool _hadForegroundFrame;
    bool _menuMode;
    bool? _pendingMenuMode;
    double _menuDebounceTimer;

    GamepadButtons _prevButtons;
    bool _ltHeld;
    bool _rtHeld;
    bool _esoBackBar;
    bool _wasSprinting;

    bool _dashActive;
    VirtualKey _dashKey;
    bool _dashWasHeld;
    double _dashElapsed;

    double _menuScrollCooldown;
    double _menuTriggerWheelCooldown;
    double _menuR3HoldTimer;
    bool _menuR3HoldFired;

    StickMath.SubPixelAccumulator _cameraAccum;
    StickMath.SubPixelAccumulator _cursorAccum;

    string? _cachedPreset;
    IReadOnlyDictionary<string, string>? _cachedCustomRef;
    List<ChordRule> _compiledCameraRules = [];

    public bool IsMenuMode => _menuMode;
    public bool IsEsoBackBar => _esoBackBar;

    public void Update(GamepadState state, GameFocusState focus, GamepadConfig config, TimeSpan dt, IInputSink sink)
    {
        ArgumentNullException.ThrowIfNull(config);
        ArgumentNullException.ThrowIfNull(sink);

        double dtSec = Math.Clamp(dt.TotalSeconds, 0.0, 0.25);

        if (!state.Connected || !focus.IsGameForeground)
        {
            Reset(sink);
            return;
        }

        if (!_hadForegroundFrame)
        {
            _hadForegroundFrame = true;
            _menuMode = focus.IsCursorVisible;
            _pendingMenuMode = null;
            _menuDebounceTimer = 0;
        }
        else if (focus.IsCursorVisible != _menuMode)
        {
            if (_pendingMenuMode == focus.IsCursorVisible)
            {
                _menuDebounceTimer += dtSec;
                if (_menuDebounceTimer >= CursorModeDebounceSeconds)
                {
                    SwitchMode(focus.IsCursorVisible, sink);
                }
            }
            else
            {
                _pendingMenuMode = focus.IsCursorVisible;
                _menuDebounceTimer = 0;
            }
        }
        else
        {
            _pendingMenuMode = null;
            _menuDebounceTimer = 0;
        }

        _ltHeld = _ltHeld ? state.LeftTrigger >= TriggerReleaseThreshold : state.LeftTrigger >= TriggerPressThreshold;
        _rtHeld = _rtHeld ? state.RightTrigger >= TriggerReleaseThreshold : state.RightTrigger >= TriggerPressThreshold;

        AdvanceTaps(dtSec);

        if (_menuMode)
            UpdateMenuMode(state, config, dtSec, sink);
        else
            UpdateCameraMode(state, config, dtSec, sink);

        FlushHeldDesired(sink);
        _prevButtons = state.Buttons;
    }

    public void Reset(IInputSink sink)
    {
        ArgumentNullException.ThrowIfNull(sink);
        _hadForegroundFrame = false;
        _menuMode = false;
        _pendingMenuMode = null;
        _menuDebounceTimer = 0;
        _prevButtons = GamepadButtons.None;
        _ltHeld = false;
        _rtHeld = false;
        _wasSprinting = false;
        _dashActive = false;
        _dashElapsed = 0;
        _menuScrollCooldown = 0;
        _menuTriggerWheelCooldown = 0;
        _menuR3HoldTimer = 0;
        _menuR3HoldFired = false;
        _latched.Clear();
        _menuDPadRepeatTimers.Clear();
        _activeTaps.Clear();
        _cameraAccum.Reset();
        _cursorAccum.Reset();
        ReleaseOutputs(sink);
    }

    void SwitchMode(bool toMenu, IInputSink sink)
    {
        _menuMode = toMenu;
        _pendingMenuMode = null;
        _menuDebounceTimer = 0;
        _wasSprinting = false;
        _dashActive = false;
        _dashElapsed = 0;
        _menuScrollCooldown = 0;
        _menuTriggerWheelCooldown = 0;
        _menuR3HoldTimer = 0;
        _menuR3HoldFired = false;
        _latched.Clear();
        _menuDPadRepeatTimers.Clear();
        _activeTaps.Clear();
        _cameraAccum.Reset();
        _cursorAccum.Reset();
        ReleaseOutputs(sink);
    }

    void ReleaseOutputs(IInputSink sink)
    {
        foreach (VirtualKey key in _heldKeys)
            sink.KeyUp(key);
        _heldKeys.Clear();

        foreach (MouseButton btn in _heldMouse)
            sink.MouseUp(btn);
        _heldMouse.Clear();

        sink.ReleaseAll();
    }

    // Tracked desired outputs per tick before calling FlushHeldDesired.
    readonly HashSet<VirtualKey> _desiredKeys = [];
    readonly HashSet<MouseButton> _desiredMouse = [];

    void FlushHeldDesired(IInputSink sink)
    {
        // Include any active non-blocking tap pulses (plus their modifiers) in desired keys.
        foreach (ActiveTap tap in _activeTaps)
        {
            if (tap.Modifier is { } mod)
                _desiredKeys.Add(mod);
            _desiredKeys.Add(tap.Key);
        }

        // KeyUp first for released keys, KeyDown for newly pressed keys.
        if (_heldKeys.Count > 0)
        {
            var toRelease = new List<VirtualKey>();
            foreach (VirtualKey k in _heldKeys)
            {
                if (!_desiredKeys.Contains(k))
                    toRelease.Add(k);
            }
            foreach (VirtualKey k in toRelease)
            {
                sink.KeyUp(k);
                _heldKeys.Remove(k);
            }
        }

        foreach (VirtualKey k in _desiredKeys)
        {
            if (_heldKeys.Add(k))
                sink.KeyDown(k);
        }

        if (_heldMouse.Count > 0)
        {
            var toReleaseMouse = new List<MouseButton>();
            foreach (MouseButton b in _heldMouse)
            {
                if (!_desiredMouse.Contains(b))
                    toReleaseMouse.Add(b);
            }
            foreach (MouseButton b in toReleaseMouse)
            {
                sink.MouseUp(b);
                _heldMouse.Remove(b);
            }
        }

        foreach (MouseButton b in _desiredMouse)
        {
            if (_heldMouse.Add(b))
                sink.MouseDown(b);
        }

        _desiredKeys.Clear();
        _desiredMouse.Clear();
    }

    void ScheduleTap(VirtualKey key, VirtualKey? modifier = null, double duration = TapPulseSeconds)
    {
        // Restart pulse if already queued for the same key.
        for (int i = _activeTaps.Count - 1; i >= 0; i--)
        {
            if (_activeTaps[i].Key == key && _activeTaps[i].Modifier == modifier)
                _activeTaps.RemoveAt(i);
        }
        _activeTaps.Add(new ActiveTap(key, modifier, duration));
    }

    void AdvanceTaps(double dtSec)
    {
        for (int i = _activeTaps.Count - 1; i >= 0; i--)
        {
            ActiveTap tap = _activeTaps[i];
            tap.Remaining -= dtSec;
            if (tap.Remaining <= 0)
                _activeTaps.RemoveAt(i);
            else
                _activeTaps[i] = tap;
        }
    }

    void UpdateCameraMode(GamepadState state, GamepadConfig config, double dtSec, IInputSink sink)
    {
        // 1. Left Stick -> WASD + Outer-Ring Sprint + Smart Double-Tap Dash pulse override.
        var (w, s, a, d, sprint) = StickMath.EvaluateMovement(
            state.LeftX, state.LeftY, (float)config.LeftDeadzone, config.OuterRingSprint, _wasSprinting);
        _wasSprinting = sprint;

        if (w) _desiredKeys.Add(VirtualKey.W);
        if (s) _desiredKeys.Add(VirtualKey.S);
        if (a) _desiredKeys.Add(VirtualKey.A);
        if (d) _desiredKeys.Add(VirtualKey.D);
        if (sprint) _desiredKeys.Add(VirtualKey.LeftShift);

        if (_dashActive)
        {
            _dashElapsed += dtSec;
            bool forceDown = EvaluateDashKeyState(_dashWasHeld, _dashElapsed, out bool finished);
            if (finished)
            {
                _dashActive = false;
            }
            else if (forceDown)
            {
                _desiredKeys.Add(_dashKey);
            }
            else
            {
                _desiredKeys.Remove(_dashKey);
            }
        }

        // 2. Right Stick -> smooth 250 Hz relative mouse camera motion.
        var (cdx, cdy) = StickMath.ComputeCameraDelta(
            state.RightX, state.RightY, (float)config.RightDeadzone,
            config.CameraSensitivityX, config.CameraSensitivityY, config.InvertCameraY, dtSec);
        var (ix, iy) = _cameraAccum.Accumulate(cdx, cdy);
        if (ix != 0 || iy != 0)
            sink.MouseMove(ix, iy);

        // 3. Ensure chord rule table is up to date.
        EnsureCameraRules(config);

        // 4. Process currently released buttons from _latched first (handles tap-if-short actions).
        foreach (GamepadButtons btn in PrimaryButtons)
        {
            if (state.Has(btn))
                continue;
            if (_latched.Remove(btn, out LatchedAction? latched))
                HandleLatchedRelease(latched);
        }

        // 5. Process rising edges and active held latched actions.
        foreach (GamepadButtons btn in PrimaryButtons)
        {
            bool down = state.Has(btn);
            bool wasDown = (_prevButtons & btn) == btn;

            if (down && !wasDown)
            {
                ChordRule? matched = FindBestCameraRule(btn, state.Buttons, config);
                if (matched is not null)
                    StartLatchedAction(btn, matched.Value, w, s, a, d, sink);
            }
            else if (down && _latched.TryGetValue(btn, out LatchedAction? held))
            {
                held.HeldTime += dtSec;
                UpdateLatchedHold(held);
            }
        }
    }

    static bool EvaluateDashKeyState(bool wasHeld, double elapsed, out bool finished)
    {
        if (wasHeld)
        {
            if (elapsed < 0.018) { finished = false; return false; }
            if (elapsed < 0.040) { finished = false; return true; }
            if (elapsed < 0.058) { finished = false; return false; }
            finished = true;
            return false;
        }

        if (elapsed < 0.022) { finished = false; return true; }
        if (elapsed < 0.040) { finished = false; return false; }
        if (elapsed < 0.062) { finished = false; return true; }
        finished = true;
        return false;
    }

    void StartSmartDash(bool w, bool s, bool a, bool d)
    {
        if (_dashActive)
            return;
        _dashKey = w ? VirtualKey.W
            : s ? VirtualKey.S
            : a ? VirtualKey.A
            : d ? VirtualKey.D
            : VirtualKey.S;
        _dashWasHeld = w || s || a || d;
        _dashElapsed = 0;
        _dashActive = true;
        // Apply t = 0 initial edge state immediately on the trigger tick.
        if (_dashWasHeld)
            _desiredKeys.Remove(_dashKey);
        else
            _desiredKeys.Add(_dashKey);
    }

    void StartLatchedAction(GamepadButtons btn, ChordRule rule, bool w, bool s, bool a, bool d, IInputSink sink)
    {
        switch (rule.Kind)
        {
            case ActionKind.HoldKey:
                _desiredKeys.Add(rule.PrimaryKey);
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.Dash:
                StartSmartDash(w, s, a, d);
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.EsoBarSwap:
                _esoBackBar = !_esoBackBar;
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.Wheel:
                sink.MouseWheel(rule.WheelDelta);
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.HoldWithFlyout:
                // Fire primary key right away (zero combat latency), plus open flyout if held out of combat.
                _desiredKeys.Add(rule.PrimaryKey);
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.TapOrHold:
                // Defer tap until release before HoldThreshold; if held past threshold, fire HoldKey.
                _latched[btn] = new LatchedAction(rule);
                break;

            case ActionKind.TapImmediate:
                ScheduleTap(rule.PrimaryKey, rule.ModifierKey);
                _latched[btn] = new LatchedAction(rule);
                break;
        }
    }

    void UpdateLatchedHold(LatchedAction held)
    {
        switch (held.Rule.Kind)
        {
            case ActionKind.HoldKey:
                _desiredKeys.Add(held.Rule.PrimaryKey);
                break;

            case ActionKind.HoldWithFlyout:
                _desiredKeys.Add(held.Rule.PrimaryKey);
                if (!held.HoldTriggered && held.HeldTime >= held.Rule.HoldThreshold)
                {
                    held.HoldTriggered = true;
                    if (held.Rule.HoldKey is { } flyoutKey)
                        ScheduleTap(flyoutKey);
                }
                break;

            case ActionKind.TapOrHold:
                if (!held.HoldTriggered && held.HeldTime >= held.Rule.HoldThreshold)
                {
                    held.HoldTriggered = true;
                    if (held.Rule.HoldKey is { } holdKey)
                        ScheduleTap(holdKey);
                }
                break;
        }
    }

    void HandleLatchedRelease(LatchedAction latched)
    {
        if (latched.Rule.Kind == ActionKind.TapOrHold && !latched.HoldTriggered)
            ScheduleTap(latched.Rule.PrimaryKey, latched.Rule.ModifierKey);
    }

    ChordRule? FindBestCameraRule(GamepadButtons btn, GamepadButtons allButtons, GamepadConfig config)
    {
        string preset = GamepadPresets.Normalize(config.Preset);
        bool backBar = preset == GamepadPresets.Eso && _esoBackBar;

        ChordRule? best = null;
        foreach (ChordRule rule in _compiledCameraRules)
        {
            if (rule.PrimaryButton != btn)
                continue;
            if (rule.RequiresLt && !_ltHeld)
                continue;
            if (rule.RequiresRt && !_rtHeld)
                continue;
            if (rule.RequiresBar2 && !backBar)
                continue;
            if (rule.ExtraModifiers != GamepadButtons.None && (allButtons & rule.ExtraModifiers) != rule.ExtraModifiers)
                continue;

            if (best is null || rule.Specificity > best.Value.Specificity)
                best = rule;
        }
        return best;
    }

    void EnsureCameraRules(GamepadConfig config)
    {
        string preset = GamepadPresets.Normalize(config.Preset);
        bool cacheMatch = string.Equals(_cachedPreset, preset, StringComparison.Ordinal)
            && ReferenceEquals(_cachedCustomRef, config.CustomBindings)
            && DictionariesEqual(_customRuleCache, config.CustomBindings);
        if (cacheMatch)
            return;

        _cachedPreset = preset;
        _cachedCustomRef = config.CustomBindings;
        _customRuleCache.Clear();
        if (config.CustomBindings is not null)
        {
            foreach (var (k, v) in config.CustomBindings)
                _customRuleCache[k] = v;
        }

        Dictionary<string, string> effective = GamepadBindings.EffectiveBindings(config);
        var rules = new List<ChordRule>();

        // 1. Canonical user-configurable actions.
        foreach (string actionId in GamepadBindings.ActionIds)
        {
            if (!effective.TryGetValue(actionId, out string? chord) || string.IsNullOrWhiteSpace(chord))
                continue;
            if (!TryCreateRule(actionId, chord, out ChordRule parsed))
                continue;
            rules.Add(parsed);
        }

        // 2. Built-in camera mode helpers (never overwrite explicit higher/equal bindings for the exact same chord).
        if (preset != GamepadPresets.Eso)
        {
            AddHelperIfFree(rules, "LT+RT+Y", ActionKind.HoldKey, VirtualKey.R);
            AddHelperIfFree(rules, "LT+RT+X", ActionKind.HoldKey, VirtualKey.X);
            AddHelperIfFree(rules, "LT+RT+B", ActionKind.HoldKey, VirtualKey.D9);
            AddHelperIfFree(rules, "LT+RT+A", ActionKind.HoldKey, VirtualKey.T);
            AddHelperIfFree(rules, "LT+DLeft", ActionKind.Wheel, default, wheelDelta: -120);
            AddHelperIfFree(rules, "LT+DRight", ActionKind.Wheel, default, wheelDelta: 120);
        }
        else
        {
            // ESO preset swaps front/back action bars with D-Pad Left unless overridden.
            if (config.CustomBindings is null || !UsesPrimary(effective, GamepadButtons.DPadLeft))
                AddHelperIfFree(rules, "DLeft", ActionKind.EsoBarSwap, default);
        }

        // R3: tap = soft-target / clear (F22), hold 0.40s = toggle Free Cursor (F21).
        AddHelperIfFree(rules, "R3", ActionKind.TapOrHold, VirtualKey.F22, holdKey: VirtualKey.F21, holdThreshold: HoldLongSeconds);

        // PlayStation Touchpad acts as View (Map) alias unless explicitly bound.
        if (TryParseChord("Touchpad", out bool tpLt, out bool tpRt, out bool tpB2, out var tpExtra, out var tpPrimary))
        {
            if (!HasExactChord(rules, tpLt, tpRt, tpB2, tpExtra, tpPrimary))
            {
                VirtualKey mapKey = VirtualKey.M;
                rules.Add(new ChordRule("map_touchpad", tpLt, tpRt, tpB2, tpExtra, tpPrimary, ActionKind.TapImmediate, mapKey));
            }
        }

        _compiledCameraRules = rules;
    }

    static bool UsesPrimary(Dictionary<string, string> effective, GamepadButtons btn)
    {
        foreach (string chord in effective.Values)
        {
            if (TryParseChord(chord, out bool lt, out bool rt, out bool b2, out var extra, out var primary)
                && !lt && !rt && !b2 && extra == GamepadButtons.None && primary == btn)
                return true;
        }
        return false;
    }

    static void AddHelperIfFree(
        List<ChordRule> rules,
        string chord,
        ActionKind kind,
        VirtualKey primaryKey,
        VirtualKey? holdKey = null,
        double holdThreshold = 0,
        int wheelDelta = 0)
    {
        if (!TryParseChord(chord, out bool lt, out bool rt, out bool b2, out var extra, out var primary))
            return;
        if (HasExactChord(rules, lt, rt, b2, extra, primary))
            return;
        rules.Add(new ChordRule("helper:" + chord, lt, rt, b2, extra, primary, kind, primaryKey, null, holdKey, holdThreshold, wheelDelta));
    }

    static bool HasExactChord(List<ChordRule> rules, bool lt, bool rt, bool b2, GamepadButtons extra, GamepadButtons primary) =>
        rules.Any(r => r.RequiresLt == lt && r.RequiresRt == rt && r.RequiresBar2 == b2
            && r.ExtraModifiers == extra && r.PrimaryButton == primary);

    static bool TryCreateRule(string actionId, string chord, out ChordRule rule)
    {
        rule = default;
        if (!TryParseChord(chord, out bool lt, out bool rt, out bool b2, out var extra, out var primary))
            return false;

        rule = actionId switch
        {
            "las1" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D1),
            "las2" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D2),
            "las3" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D3),
            "las4" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D4),
            "las5" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D5),
            "las6" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D6),
            "las7" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D7),
            "las8" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D8),
            "innate" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldWithFlyout, VirtualKey.R, HoldKey: VirtualKey.F20, HoldThreshold: FlyoutHoldSeconds),
            "potion" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldWithFlyout, VirtualKey.X, HoldKey: VirtualKey.F24, HoldThreshold: FlyoutHoldSeconds),
            "gadget" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.D9),
            "quest_path" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.T),
            "interact" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.F),
            "jump" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.Space),
            "dash" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.Dash, VirtualKey.S),
            "vacuum" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.V),
            "mount" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.Z),
            "path" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.HoldKey, VirtualKey.G),
            "target_enemy" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.TapOrHold, VirtualKey.Tab, HoldKey: VirtualKey.F19, HoldThreshold: HoldShortSeconds),
            "target_friend" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.TapOrHold, VirtualKey.Tab, ModifierKey: VirtualKey.LeftCtrl, HoldKey: VirtualKey.F1, HoldThreshold: HoldShortSeconds),
            "autorun" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.TapImmediate, VirtualKey.NumLock),
            "map" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.TapImmediate, VirtualKey.M),
            "menu" => new ChordRule(actionId, lt, rt, b2, extra, primary, ActionKind.TapOrHold, VirtualKey.Escape, HoldKey: VirtualKey.F23, HoldThreshold: HoldLongSeconds),
            _ => default,
        };
        return rule.ActionId is not null;
    }

    static bool TryParseChord(
        string chord,
        out bool lt,
        out bool rt,
        out bool bar2,
        out GamepadButtons extraModifiers,
        out GamepadButtons primaryButton)
    {
        lt = false;
        rt = false;
        bar2 = false;
        extraModifiers = GamepadButtons.None;
        primaryButton = GamepadButtons.None;

        string[] parts = chord.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 0)
            return false;

        for (int i = 0; i < parts.Length - 1; i++)
        {
            string mod = parts[i].Trim().ToLowerInvariant();
            switch (mod)
            {
                case "lt": lt = true; break;
                case "rt": rt = true; break;
                case "bar2": bar2 = true; break;
                default:
                    if (TryParseButton(mod, out GamepadButtons modBtn))
                        extraModifiers |= modBtn;
                    else
                        return false;
                    break;
            }
        }

        return TryParseButton(parts[^1], out primaryButton);
    }

    static bool TryParseButton(string token, out GamepadButtons button)
    {
        button = token.Trim().ToLowerInvariant() switch
        {
            "a" => GamepadButtons.A,
            "b" => GamepadButtons.B,
            "x" => GamepadButtons.X,
            "y" => GamepadButtons.Y,
            "lb" => GamepadButtons.LeftShoulder,
            "rb" => GamepadButtons.RightShoulder,
            "l3" => GamepadButtons.LeftStick,
            "r3" => GamepadButtons.RightStick,
            "view" or "back" or "select" => GamepadButtons.View,
            "menu" or "start" or "options" => GamepadButtons.Menu,
            "touchpad" or "pad" => GamepadButtons.Touchpad,
            "dup" or "d-up" => GamepadButtons.DPadUp,
            "ddown" or "d-dn" or "d-down" => GamepadButtons.DPadDown,
            "dleft" or "d-lt" or "d-left" => GamepadButtons.DPadLeft,
            "dright" or "d-rt" or "d-right" => GamepadButtons.DPadRight,
            _ => GamepadButtons.None,
        };
        return button != GamepadButtons.None;
    }

    void UpdateMenuMode(GamepadState state, GamepadConfig config, double dtSec, IInputSink sink)
    {
        // Right Stick -> virtual cursor pointer (never inverted).
        var (mdx, mdy) = StickMath.ComputeCameraDelta(
            state.RightX, state.RightY, (float)config.RightDeadzone,
            1.0, 1.0, invertY: false, dtSec, config.MenuCursorSpeed);
        var (ix, iy) = _cursorAccum.Accumulate(mdx, mdy);
        if (ix != 0 || iy != 0)
            sink.MouseMove(ix, iy);

        // Left Stick Y -> smooth scrolling (~12 Hz).
        _menuScrollCooldown = Math.Max(0, _menuScrollCooldown - dtSec);
        var (_, lny, lmag) = StickMath.ApplyRadialDeadzone(state.LeftX, state.LeftY, (float)config.LeftDeadzone);
        if (lmag > 0 && Math.Abs(lny) >= 0.40f && _menuScrollCooldown <= 0)
        {
            sink.MouseWheel(lny > 0 ? 120 : -120);
            _menuScrollCooldown = 1.0 / 12.0;
        }

        // LT / RT -> scroll down / up (~8 Hz).
        _menuTriggerWheelCooldown = Math.Max(0, _menuTriggerWheelCooldown - dtSec);
        if ((_ltHeld || _rtHeld) && _menuTriggerWheelCooldown <= 0)
        {
            if (_rtHeld && !_ltHeld)
                sink.MouseWheel(120);
            else if (_ltHeld && !_rtHeld)
                sink.MouseWheel(-120);
            _menuTriggerWheelCooldown = 0.125;
        }

        // D-Pad -> F13..F16 with repeat.
        foreach (var (btn, key) in MenuDPadNav)
        {
            if (state.Has(btn))
            {
                if ((_prevButtons & btn) == 0)
                {
                    ScheduleTap(key);
                    _menuDPadRepeatTimers[btn] = DPadRepeatDelaySeconds;
                }
                else
                {
                    double remaining = _menuDPadRepeatTimers.GetValueOrDefault(btn, DPadRepeatDelaySeconds) - dtSec;
                    if (remaining <= 0)
                    {
                        ScheduleTap(key);
                        remaining = DPadRepeatIntervalSeconds;
                    }
                    _menuDPadRepeatTimers[btn] = remaining;
                }
            }
            else
            {
                _menuDPadRepeatTimers.Remove(btn);
            }
        }

        // Face & Bumper buttons.
        if (state.Has(GamepadButtons.A))
            _desiredMouse.Add(MouseButton.Left);
        if (state.Has(GamepadButtons.X))
            _desiredMouse.Add(MouseButton.Right);

        if (RisingEdge(state.Buttons, GamepadButtons.B) || RisingEdge(state.Buttons, GamepadButtons.Menu))
            ScheduleTap(VirtualKey.Escape);
        if (RisingEdge(state.Buttons, GamepadButtons.Y))
            ScheduleTap(VirtualKey.F17);
        if (RisingEdge(state.Buttons, GamepadButtons.LeftShoulder))
            ScheduleTap(VirtualKey.F18);
        if (RisingEdge(state.Buttons, GamepadButtons.RightShoulder))
            ScheduleTap(VirtualKey.F19);
        if (RisingEdge(state.Buttons, GamepadButtons.View) || RisingEdge(state.Buttons, GamepadButtons.Touchpad))
            ScheduleTap(VirtualKey.M);

        // Hold R3 (0.40 s) to toggle Free Cursor off.
        if (state.Has(GamepadButtons.RightStick))
        {
            if (!_menuR3HoldFired)
            {
                _menuR3HoldTimer += dtSec;
                if (_menuR3HoldTimer >= HoldLongSeconds)
                {
                    _menuR3HoldFired = true;
                    ScheduleTap(VirtualKey.F21);
                }
            }
        }
        else
        {
            _menuR3HoldTimer = 0;
            _menuR3HoldFired = false;
        }
    }

    bool RisingEdge(GamepadButtons current, GamepadButtons button) =>
        (current & button) == button && (_prevButtons & button) == 0;

    static bool DictionariesEqual(Dictionary<string, string> a, Dictionary<string, string>? b)
    {
        if (b is null) return a.Count == 0;
        if (a.Count != b.Count) return false;
        foreach (var (k, v) in a)
        {
            if (!b.TryGetValue(k, out string? bv) || !string.Equals(v, bv, StringComparison.Ordinal))
                return false;
        }
        return true;
    }

    enum ActionKind
    {
        HoldKey,
        Dash,
        EsoBarSwap,
        Wheel,
        HoldWithFlyout,
        TapOrHold,
        TapImmediate,
    }

    readonly record struct ChordRule(
        string ActionId,
        bool RequiresLt,
        bool RequiresRt,
        bool RequiresBar2,
        GamepadButtons ExtraModifiers,
        GamepadButtons PrimaryButton,
        ActionKind Kind,
        VirtualKey PrimaryKey,
        VirtualKey? ModifierKey = null,
        VirtualKey? HoldKey = null,
        double HoldThreshold = 0,
        int WheelDelta = 0)
    {
        public int Specificity =>
            (RequiresLt ? 1 : 0)
            + (RequiresRt ? 1 : 0)
            + (RequiresBar2 ? 1 : 0)
            + BitOperations.PopCount((uint)ExtraModifiers);
    }

    sealed class LatchedAction(ChordRule rule)
    {
        public ChordRule Rule { get; } = rule;
        public double HeldTime { get; set; }
        public bool HoldTriggered { get; set; }
    }

    struct ActiveTap(VirtualKey key, VirtualKey? modifier, double remaining)
    {
        public VirtualKey Key = key;
        public VirtualKey? Modifier = modifier;
        public double Remaining = remaining;
    }
}
