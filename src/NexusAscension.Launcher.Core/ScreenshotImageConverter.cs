using System.Buffers.Binary;
using System.IO.Compression;

namespace NexusAscension.Launcher.Core;

/// <summary>Result of validating or converting a WildStar screenshot before upload.</summary>
public sealed record PreparedScreenshot(
    byte[]? Bytes,
    string? ContentType,
    int Width,
    int Height,
    bool ConvertedFromBmp,
    string? Error)
{
    public bool Success => Bytes is not null && ContentType is not null && Error is null;

    public static PreparedScreenshot Fail(string error) => new(null, null, 0, 0, false, error);
}

/// <summary>
/// Pure-managed screenshot validator and BMP-to-PNG converter.
/// Accepts PNG and JPEG directly (validated by magic bytes and dimensions), converts WildStar uncompressed
/// 24/32-bit BMP screenshots to compressed RGB PNG (downscaling if needed to fit <c>maxBytes</c>), and refuses
/// unsupported or corrupt files before anything is uploaded.
/// </summary>
public static class ScreenshotImageConverter
{
    public const long DefaultMaxBytes = 8 * 1024 * 1024;
    public const long MaxSourceBmpBytes = 96 * 1024 * 1024;
    public const int MaxSide = 16384;
    public const long MaxPixels = 100_000_000;

    static readonly byte[] PngSignature = [0x89, (byte)'P', (byte)'N', (byte)'G', 0x0D, 0x0A, 0x1A, 0x0A];
    static readonly uint[] CrcTable = BuildCrcTable();

    /// <summary>Reads a screenshot file from disk and prepares PNG or JPEG bytes within <paramref name="maxBytes"/>.</summary>
    public static PreparedScreenshot PrepareFile(string filePath, long maxBytes = DefaultMaxBytes)
    {
        if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath))
            return PreparedScreenshot.Fail("Screenshot file was not found.");

        long effectiveMax = maxBytes > 0 ? maxBytes : DefaultMaxBytes;
        try
        {
            var info = new FileInfo(filePath);
            if (info.Length == 0)
                return PreparedScreenshot.Fail("The screenshot file is empty.");

            // Allow raw BMPs larger than maxBytes (they shrink dramatically once converted to PNG),
            // but guard memory before reading any arbitrary file.
            long readLimit = Math.Max(effectiveMax, MaxSourceBmpBytes);
            if (info.Length > readLimit)
                return PreparedScreenshot.Fail($"Screenshot file is too large ({info.Length / (1024 * 1024)} MiB).");

            byte[] raw;
            using (var fs = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                raw = new byte[fs.Length];
                fs.ReadExactly(raw);
            }
            return PrepareBytes(raw, effectiveMax);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return PreparedScreenshot.Fail($"Couldn't read screenshot file: {ex.Message}");
        }
    }

    /// <summary>Validates PNG/JPEG bytes or converts 24/32-bit BMP bytes to PNG within <paramref name="maxBytes"/>.</summary>
    public static PreparedScreenshot PrepareBytes(byte[] data, long maxBytes = DefaultMaxBytes)
    {
        if (data.Length == 0)
            return PreparedScreenshot.Fail("The screenshot file is empty.");
        long effectiveMax = maxBytes > 0 ? maxBytes : DefaultMaxBytes;

        if (HasPngSignature(data))
            return ValidatePng(data, effectiveMax);

        if (data.Length >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF)
            return ValidateJpeg(data, effectiveMax);

        if (data.Length >= 2 && data[0] == (byte)'B' && data[1] == (byte)'M')
            return ConvertBmpToPng(data, effectiveMax);

        return PreparedScreenshot.Fail("Unsupported screenshot format (only PNG, JPEG, and BMP are supported).");
    }

    static bool HasPngSignature(ReadOnlySpan<byte> data) =>
        data.Length >= PngSignature.Length && data[..PngSignature.Length].SequenceEqual(PngSignature);

    static bool DimensionsValid(int width, int height) =>
        width > 0 && height > 0 && width <= MaxSide && height <= MaxSide && (long)width * height <= MaxPixels;

    static PreparedScreenshot ValidatePng(byte[] data, long maxBytes)
    {
        int pos = PngSignature.Length;
        int width = 0, height = 0;
        bool sawIhdr = false, sawIdat = false, sawIend = false;

        while (pos < data.Length)
        {
            if (pos + 12 > data.Length)
                return PreparedScreenshot.Fail("The PNG screenshot is truncated or malformed.");

            uint len = BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(pos, 4));
            if (len > 0x7FFF_FFFF)
                return PreparedScreenshot.Fail("The PNG screenshot is malformed.");

            long next = (long)pos + 12 + len;
            if (next > data.Length)
                return PreparedScreenshot.Fail("The PNG screenshot is truncated or malformed.");

            ReadOnlySpan<byte> type = data.AsSpan(pos + 4, 4);
            if (!sawIhdr)
            {
                if (!type.SequenceEqual("IHDR"u8) || len != 13)
                    return PreparedScreenshot.Fail("The PNG screenshot is missing a valid IHDR header.");
                width = (int)BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(pos + 8, 4));
                height = (int)BinaryPrimitives.ReadUInt32BigEndian(data.AsSpan(pos + 12, 4));
                if (!DimensionsValid(width, height))
                    return PreparedScreenshot.Fail("The PNG screenshot has invalid dimensions.");
                sawIhdr = true;
            }
            else if (type.SequenceEqual("IHDR"u8))
            {
                return PreparedScreenshot.Fail("The PNG screenshot has duplicate IHDR chunks.");
            }
            else if (type.SequenceEqual("IDAT"u8))
            {
                sawIdat = true;
            }
            else if (type.SequenceEqual("IEND"u8))
            {
                if (len != 0)
                    return PreparedScreenshot.Fail("The PNG screenshot has a malformed IEND chunk.");
                sawIend = true;
                break;
            }

            pos = (int)next;
        }

        if (!sawIhdr || !sawIdat || !sawIend)
            return PreparedScreenshot.Fail("The PNG screenshot is incomplete.");

        if (data.Length > maxBytes)
            return PreparedScreenshot.Fail($"The PNG screenshot ({FormatSize(data.Length)}) exceeds the {FormatSize(maxBytes)} upload limit.");

        return new PreparedScreenshot(data, "image/png", width, height, ConvertedFromBmp: false, Error: null);
    }

    static PreparedScreenshot ValidateJpeg(byte[] data, long maxBytes)
    {
        int pos = 2;
        int width = 0, height = 0;
        bool sawSof = false, sawScan = false, sawEoi = false;

        while (pos < data.Length)
        {
            if (data[pos] != 0xFF)
                return PreparedScreenshot.Fail("The JPEG screenshot is malformed.");
            while (pos < data.Length && data[pos] == 0xFF)
                pos++;
            if (pos >= data.Length)
                return PreparedScreenshot.Fail("The JPEG screenshot is truncated.");

            byte marker = data[pos++];
            if (marker == 0xD9) // EOI
            {
                sawEoi = true;
                break;
            }
            if (marker is 0x00 or 0x01 or (>= 0xD0 and <= 0xD8))
                return PreparedScreenshot.Fail("The JPEG screenshot has an unexpected marker.");

            if (pos + 2 > data.Length)
                return PreparedScreenshot.Fail("The JPEG screenshot is truncated.");
            int segLen = BinaryPrimitives.ReadUInt16BigEndian(data.AsSpan(pos, 2));
            if (segLen < 2 || pos + segLen > data.Length)
                return PreparedScreenshot.Fail("The JPEG screenshot is truncated.");

            bool isSof = marker is >= 0xC0 and <= 0xCF && marker is not (0xC4 or 0xC8 or 0xCC);
            if (isSof)
            {
                if (sawSof || segLen < 8)
                    return PreparedScreenshot.Fail("The JPEG screenshot has an invalid frame header.");
                height = BinaryPrimitives.ReadUInt16BigEndian(data.AsSpan(pos + 3, 2));
                width = BinaryPrimitives.ReadUInt16BigEndian(data.AsSpan(pos + 5, 2));
                if (!DimensionsValid(width, height))
                    return PreparedScreenshot.Fail("The JPEG screenshot has invalid dimensions.");
                sawSof = true;
            }

            pos += segLen;
            if (marker == 0xDA) // SOS
            {
                if (!sawSof)
                    return PreparedScreenshot.Fail("The JPEG screenshot has scan data before its frame header.");
                sawScan = true;
                while (pos < data.Length)
                {
                    int ff = Array.IndexOf(data, (byte)0xFF, pos);
                    if (ff < 0 || ff + 1 >= data.Length)
                        return PreparedScreenshot.Fail("The JPEG screenshot is truncated in scan data.");
                    pos = ff;
                    byte next = data[pos + 1];
                    if (next == 0x00 || next is >= 0xD0 and <= 0xD7)
                        pos += 2;
                    else if (next == 0xFF)
                        pos += 1;
                    else
                        break;
                }
            }
        }

        if (!sawSof || !sawScan || !sawEoi)
            return PreparedScreenshot.Fail("The JPEG screenshot is incomplete.");

        if (data.Length > maxBytes)
            return PreparedScreenshot.Fail($"The JPEG screenshot ({FormatSize(data.Length)}) exceeds the {FormatSize(maxBytes)} upload limit.");

        return new PreparedScreenshot(data, "image/jpeg", width, height, ConvertedFromBmp: false, Error: null);
    }

    static PreparedScreenshot ConvertBmpToPng(byte[] data, long maxBytes)
    {
        if (data.Length < 54)
            return PreparedScreenshot.Fail("The BMP screenshot is truncated or malformed.");

        uint pixelOffset = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(10, 4));
        uint dibSize = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(14, 4));
        if (dibSize < 40 || pixelOffset < 14 + dibSize || pixelOffset >= data.Length)
            return PreparedScreenshot.Fail("The BMP screenshot header is unsupported or malformed.");

        int width = BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(18, 4));
        int rawHeight = BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(22, 4));
        if (rawHeight == int.MinValue || rawHeight == 0 || width <= 0)
            return PreparedScreenshot.Fail("The BMP screenshot has invalid dimensions.");

        bool topDown = rawHeight < 0;
        int height = topDown ? -rawHeight : rawHeight;
        if (!DimensionsValid(width, height))
            return PreparedScreenshot.Fail("The BMP screenshot dimensions exceed safe limits.");

        ushort planes = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(26, 2));
        ushort bpp = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(28, 2));
        uint compression = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(30, 4));

        if (planes != 1 || bpp is not (24 or 32))
            return PreparedScreenshot.Fail($"Unsupported BMP format ({bpp}-bit). Only 24-bit and 32-bit BMP screenshots are supported.");
        if (!(compression == 0 || (compression == 3 && bpp == 32)))
            return PreparedScreenshot.Fail("Compressed BMP screenshots aren't supported.");

        int bytesPerPixel = bpp / 8;
        long strideLong = (((long)width * bytesPerPixel) + 3L) & ~3L;
        if (strideLong > int.MaxValue || pixelOffset + strideLong * height > data.Length)
            return PreparedScreenshot.Fail("The BMP screenshot pixel data is truncated.");
        int stride = (int)strideLong;

        uint rMask = 0x00FF0000, gMask = 0x0000FF00, bMask = 0x000000FF;
        if (compression == 3)
        {
            if (data.Length < 66)
                return PreparedScreenshot.Fail("The BMP screenshot bitfield header is truncated.");
            rMask = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(54, 4));
            gMask = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(58, 4));
            bMask = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(62, 4));
            if (rMask == 0 || gMask == 0 || bMask == 0)
                return PreparedScreenshot.Fail("The BMP screenshot has invalid color masks.");
        }

        byte[] rgb = new byte[(long)width * height * 3];
        int rShift = TrailingZeroCount(rMask);
        int gShift = TrailingZeroCount(gMask);
        int bShift = TrailingZeroCount(bMask);
        uint rMax = rMask >> rShift;
        uint gMax = gMask >> gShift;
        uint bMax = bMask >> bShift;

        for (int y = 0; y < height; y++)
        {
            int srcRow = topDown ? y : (height - 1 - y);
            int srcOff = (int)pixelOffset + srcRow * stride;
            int dstOff = y * width * 3;

            if (bpp == 24)
            {
                for (int x = 0; x < width; x++)
                {
                    int s = srcOff + x * 3;
                    int d = dstOff + x * 3;
                    rgb[d] = data[s + 2];     // R
                    rgb[d + 1] = data[s + 1]; // G
                    rgb[d + 2] = data[s];     // B
                }
            }
            else if (compression == 0 || (rMask == 0x00FF0000 && gMask == 0x0000FF00 && bMask == 0x000000FF))
            {
                for (int x = 0; x < width; x++)
                {
                    int s = srcOff + x * 4;
                    int d = dstOff + x * 3;
                    rgb[d] = data[s + 2];     // R
                    rgb[d + 1] = data[s + 1]; // G
                    rgb[d + 2] = data[s];     // B
                }
            }
            else
            {
                for (int x = 0; x < width; x++)
                {
                    uint px = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(srcOff + x * 4, 4));
                    int d = dstOff + x * 3;
                    rgb[d] = ScaleChannel((px & rMask) >> rShift, rMax);
                    rgb[d + 1] = ScaleChannel((px & gMask) >> gShift, gMax);
                    rgb[d + 2] = ScaleChannel((px & bMask) >> bShift, bMax);
                }
            }
        }

        int curW = width;
        int curH = height;
        byte[] curRgb = rgb;

        for (int attempt = 0; attempt < 4; attempt++)
        {
            byte[] png = EncodeRgbPng(curRgb, curW, curH);
            if (png.Length <= maxBytes)
                return new PreparedScreenshot(png, "image/png", curW, curH, ConvertedFromBmp: true, Error: null);

            if (curW < 2 || curH < 2)
                break;

            (curRgb, curW, curH) = DownscaleHalf(curRgb, curW, curH);
        }

        return PreparedScreenshot.Fail($"Converted screenshot still exceeds the {FormatSize(maxBytes)} upload limit.");
    }

    static byte ScaleChannel(uint value, uint max) =>
        max == 255 ? (byte)value : max == 0 ? (byte)0 : (byte)((value * 255 + max / 2) / max);

    static int TrailingZeroCount(uint mask)
    {
        int n = 0;
        while (n < 32 && (mask & 1u) == 0)
        {
            mask >>= 1;
            n++;
        }
        return n;
    }

    static (byte[] Rgb, int Width, int Height) DownscaleHalf(byte[] src, int srcW, int srcH)
    {
        int dstW = Math.Max(1, srcW / 2);
        int dstH = Math.Max(1, srcH / 2);
        byte[] dst = new byte[dstW * dstH * 3];
        for (int y = 0; y < dstH; y++)
        {
            int sy0 = y * 2;
            int sy1 = Math.Min(sy0 + 1, srcH - 1);
            for (int x = 0; x < dstW; x++)
            {
                int sx0 = x * 2;
                int sx1 = Math.Min(sx0 + 1, srcW - 1);
                int i00 = (sy0 * srcW + sx0) * 3;
                int i10 = (sy0 * srcW + sx1) * 3;
                int i01 = (sy1 * srcW + sx0) * 3;
                int i11 = (sy1 * srcW + sx1) * 3;
                int d = (y * dstW + x) * 3;
                dst[d] = (byte)((src[i00] + src[i10] + src[i01] + src[i11] + 2) >> 2);
                dst[d + 1] = (byte)((src[i00 + 1] + src[i10 + 1] + src[i01 + 1] + src[i11 + 1] + 2) >> 2);
                dst[d + 2] = (byte)((src[i00 + 2] + src[i10 + 2] + src[i01 + 2] + src[i11 + 2] + 2) >> 2);
            }
        }
        return (dst, dstW, dstH);
    }

    /// <summary>Encodes packed top-down 24-bit RGB pixels as a standard PNG using the Sub scanline filter.</summary>
    internal static byte[] EncodeRgbPng(byte[] rgb, int width, int height)
    {
        byte[] idat;
        using (var idatStream = new MemoryStream())
        {
            using (var zlib = new ZLibStream(idatStream, CompressionLevel.Optimal, leaveOpen: true))
            {
                int rowBytes = width * 3;
                byte[] filtered = new byte[1 + rowBytes];
                filtered[0] = 1; // PNG Sub filter (bpp = 3)
                for (int y = 0; y < height; y++)
                {
                    int rowStart = y * rowBytes;
                    for (int x = 0; x < rowBytes; x++)
                    {
                        byte cur = rgb[rowStart + x];
                        byte left = x >= 3 ? rgb[rowStart + x - 3] : (byte)0;
                        filtered[1 + x] = unchecked((byte)(cur - left));
                    }
                    zlib.Write(filtered, 0, filtered.Length);
                }
            }
            idat = idatStream.ToArray();
        }

        using var png = new MemoryStream(PngSignature.Length + 25 + 12 + idat.Length + 12);
        png.Write(PngSignature, 0, PngSignature.Length);

        Span<byte> ihdr = stackalloc byte[13];
        BinaryPrimitives.WriteUInt32BigEndian(ihdr[0..4], (uint)width);
        BinaryPrimitives.WriteUInt32BigEndian(ihdr[4..8], (uint)height);
        ihdr[8] = 8; // bit depth
        ihdr[9] = 2; // color type: Truecolor RGB
        ihdr[10] = 0;
        ihdr[11] = 0;
        ihdr[12] = 0;
        WriteChunk(png, "IHDR"u8, ihdr);
        WriteChunk(png, "IDAT"u8, idat);
        WriteChunk(png, "IEND"u8, ReadOnlySpan<byte>.Empty);
        return png.ToArray();
    }

    static void WriteChunk(Stream stream, ReadOnlySpan<byte> type, ReadOnlySpan<byte> data)
    {
        Span<byte> lenBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(lenBytes, (uint)data.Length);
        stream.Write(lenBytes);
        stream.Write(type);
        if (!data.IsEmpty)
            stream.Write(data);

        uint crc = 0xFFFF_FFFFu;
        crc = UpdateCrc(crc, type);
        crc = UpdateCrc(crc, data);
        crc ^= 0xFFFF_FFFFu;

        Span<byte> crcBytes = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(crcBytes, crc);
        stream.Write(crcBytes);
    }

    static uint UpdateCrc(uint crc, ReadOnlySpan<byte> bytes)
    {
        foreach (byte b in bytes)
            crc = CrcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
        return crc;
    }

    static uint[] BuildCrcTable()
    {
        var table = new uint[256];
        for (uint n = 0; n < 256; n++)
        {
            uint c = n;
            for (int k = 0; k < 8; k++)
                c = (c & 1) != 0 ? (0xEDB8_8320u ^ (c >> 1)) : (c >> 1);
            table[n] = c;
        }
        return table;
    }

    static string FormatSize(long bytes) =>
        bytes >= 1024 * 1024 ? $"{bytes / (1024.0 * 1024.0):0.0} MiB" : $"{Math.Max(1, bytes / 1024)} KiB";
}
