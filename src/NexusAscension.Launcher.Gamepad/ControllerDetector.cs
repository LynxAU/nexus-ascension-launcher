using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Gamepad;

/// <summary>Identifies connected hardware vendor/product IDs and maps them cleanly to display glyph sets.</summary>
public static class ControllerDetector
{
    public const ushort VendorSony = 0x054C;
    public const ushort VendorNintendo = 0x057E;
    public const ushort VendorValve = 0x28DE;
    public const ushort VendorMicrosoft = 0x045E;

    public static ControllerInfo Detect(ushort vendorId, ushort productId, string? rawName, string backend)
    {
        string cleanName = string.IsNullOrWhiteSpace(rawName) ? "" : rawName.Trim();

        if (vendorId == VendorSony)
        {
            string name = productId switch
            {
                0x0CE6 => "DualSense Wireless Controller",
                0x0DF2 => "DualSense Edge Wireless Controller",
                0x05C4 or 0x09CC or 0x0BA0 => "DualShock 4 Wireless Controller",
                _ => cleanName.Length > 0 ? cleanName : "PlayStation Controller",
            };
            return new ControllerInfo(name, vendorId, productId, GamepadGlyphs.PlayStation, backend);
        }

        if (vendorId == VendorNintendo)
        {
            string name = productId switch
            {
                0x2009 => "Switch Pro Controller",
                0x2006 => "Joy-Con (L)",
                0x2007 => "Joy-Con (R)",
                _ => cleanName.Length > 0 ? cleanName : "Nintendo Controller",
            };
            return new ControllerInfo(name, vendorId, productId, GamepadGlyphs.Nintendo, backend);
        }

        if (vendorId == VendorValve)
        {
            string name = cleanName.Length > 0 ? cleanName : "Steam Deck Controller";
            return new ControllerInfo(name, vendorId, productId, GamepadGlyphs.Xbox, backend);
        }

        if (vendorId == VendorMicrosoft)
        {
            string name = cleanName.Length > 0 ? cleanName : "Xbox Controller";
            return new ControllerInfo(name, vendorId, productId, GamepadGlyphs.Xbox, backend);
        }

        string lower = cleanName.ToLowerInvariant();
        if (lower.Contains("dualsense") || lower.Contains("dualshock") || lower.Contains("playstation")
            || lower.Contains("ps4") || lower.Contains("ps5") || lower.Contains("sony")
            || string.Equals(lower, "wireless controller", StringComparison.Ordinal))
        {
            return new ControllerInfo(cleanName.Length > 0 ? cleanName : "PlayStation Controller",
                vendorId, productId, GamepadGlyphs.PlayStation, backend);
        }

        if (lower.Contains("nintendo") || lower.Contains("switch") || lower.Contains("joy-con")
            || lower.Contains("pro controller"))
        {
            return new ControllerInfo(cleanName.Length > 0 ? cleanName : "Nintendo Controller",
                vendorId, productId, GamepadGlyphs.Nintendo, backend);
        }

        string defaultName = cleanName.Length > 0 ? cleanName : "Xbox Controller";
        return new ControllerInfo(defaultName, vendorId, productId, GamepadGlyphs.Xbox, backend);
    }
}
