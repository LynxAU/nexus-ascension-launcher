using System.Buffers.Binary;
using System.Text;

namespace NexusAscension.Launcher.Core;

public readonly record struct TimestampRepairResult(int Checked, int Repaired, string? Warning);

/// <summary>
/// Repairs file modification timestamps (<c>LastWriteTimeUtc</c>) in a WildStar install from its own
/// KCAP/XDIA <c>.index</c> manifests. On startup, <c>WildStar64.exe</c> checks each indexed file's size,
/// SHA-1 and UTC mtime within ±2 seconds (<c>20,000,000</c> ticks); ZIP archives (such as the Archive.org
/// Build 16042 download) store DOS local time, shifting timestamps by the extractor's timezone offset and
/// causing the client to fall back to the dead retail patcher (<c>WildStar.exe</c>).
/// </summary>
public static class PatchIndexTimestamps
{
    /// <summary>WildStar64.exe allows ±2.0s (20,000,000 ticks); repair anything drifted by more than 1.0s.</summary>
    public const long ToleranceTicks = 10_000_000L;

    const uint KcapMagic = 0x5041434Bu; // "KCAP"
    const uint XdiaMagic = 0x41494458u; // "XDIA"
    const int MaxBlocks = 100_000;
    const int MaxDepth = 32;
    const int FileEntryBytes = 56;

    static readonly (string IndexSubdir, string IndexName, string TargetSubdir)[] Manifests =
    [
        ("Patch", "Patch.index", "Patch"),
        ("Patch", "Client64.index", "Client64"),
        ("Patch", "Client.index", "Client"),
        ("Bootstrap", "Bootstrap.index", "Bootstrap"),
        ("Bootstrap", "Launcher.index", "Launcher"),
    ];

    public static TimestampRepairResult Repair(string? gameDir)
    {
        if (string.IsNullOrWhiteSpace(gameDir) || !Directory.Exists(gameDir))
            return new(0, 0, null);

        int checkedCount = 0;
        int repairedCount = 0;
        string? firstError = null;

        foreach (var (indexSubdir, indexName, targetSubdir) in Manifests)
        {
            string indexPath = Path.Combine(gameDir, indexSubdir, indexName);
            string targetDir = Path.Combine(gameDir, targetSubdir);
            if (!File.Exists(indexPath) || !Directory.Exists(targetDir))
                continue;

            byte[] data;
            try
            {
                data = File.ReadAllBytes(indexPath);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                firstError ??= $"Couldn't read {indexName}: {ex.Message}";
                continue;
            }

            RepairFromIndexBytes(data, targetDir, ref checkedCount, ref repairedCount, ref firstError);
        }

        string? warning = firstError is null
            ? null
            : $"Couldn't repair some client file timestamps ({firstError}).";
        return new(checkedCount, repairedCount, warning);
    }

    internal static uint? ReadBuild(string indexPath)
    {
        try
        {
            var info = new FileInfo(indexPath);
            if (!info.Exists || info.Length is < 0x230 or > 1024 * 1024)
                return null;
            byte[] data = File.ReadAllBytes(indexPath);
            if (HeaderOffset(data, out _, out _) is int offset)
            {
                uint build = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(offset + 8));
                return build == 0 ? null : build;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return null;
    }

    static int? HeaderOffset(byte[] data, out int btOff, out int btCnt)
    {
        btOff = btCnt = 0;
        if (data.Length < 0x230)
            return null;

        ReadOnlySpan<byte> span = data;
        if (BinaryPrimitives.ReadUInt32LittleEndian(span) != KcapMagic)
            return null;

        ulong btOffU = BinaryPrimitives.ReadUInt64LittleEndian(span.Slice(0x218, 8));
        ulong btCntU = BinaryPrimitives.ReadUInt64LittleEndian(span.Slice(0x220, 8));
        ulong aidxBlkU = BinaryPrimitives.ReadUInt64LittleEndian(span.Slice(0x228, 8));

        if (btCntU == 0 || btCntU > MaxBlocks || btOffU > (ulong)data.Length)
            return null;
        if (btCntU * 16 > (ulong)data.Length - btOffU || aidxBlkU >= btCntU)
            return null;

        btOff = (int)btOffU;
        btCnt = (int)btCntU;
        int aidxEntryOff = btOff + (int)aidxBlkU * 16;
        ulong aidxOffU = BinaryPrimitives.ReadUInt64LittleEndian(span.Slice(aidxEntryOff, 8));
        ulong aidxSzU = BinaryPrimitives.ReadUInt64LittleEndian(span.Slice(aidxEntryOff + 8, 8));

        if (aidxOffU > (ulong)data.Length || aidxSzU < 16 || aidxSzU > (ulong)data.Length - aidxOffU)
            return null;

        int aidxOff = (int)aidxOffU;
        if (BinaryPrimitives.ReadUInt32LittleEndian(span.Slice(aidxOff, 4)) != XdiaMagic)
            return null;

        return aidxOff;
    }

    static void RepairFromIndexBytes(
        byte[] data,
        string targetDir,
        ref int checkedCount,
        ref int repairedCount,
        ref string? firstError)
    {
        if (HeaderOffset(data, out int btOff, out int btCnt) is not int aidxOff)
            return;
        ReadOnlySpan<byte> span = data;
        uint rootBlk = BinaryPrimitives.ReadUInt32LittleEndian(span.Slice(aidxOff + 12, 4));
        string targetRootFull = Path.GetFullPath(targetDir);
        string targetRootPrefix = targetRootFull.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;
        var visited = new HashSet<uint>();

        WalkBlock(span, btOff, btCnt, rootBlk, "", targetRootFull, targetRootPrefix, visited, 0,
            ref checkedCount, ref repairedCount, ref firstError);
    }

    static void WalkBlock(
        ReadOnlySpan<byte> data,
        int btOff,
        int btCnt,
        uint blkIdx,
        string relDir,
        string targetRootFull,
        string targetRootPrefix,
        HashSet<uint> visited,
        int depth,
        ref int checkedCount,
        ref int repairedCount,
        ref string? firstError)
    {
        if (depth > MaxDepth || blkIdx >= (uint)btCnt || !visited.Add(blkIdx))
            return;

        int entryOff = btOff + (int)blkIdx * 16;
        ulong blkOffU = BinaryPrimitives.ReadUInt64LittleEndian(data.Slice(entryOff, 8));
        ulong blkSzU = BinaryPrimitives.ReadUInt64LittleEndian(data.Slice(entryOff + 8, 8));
        if (blkOffU > (ulong)data.Length || blkSzU < 8 || blkSzU > (ulong)data.Length - blkOffU)
            return;

        int blkOff = (int)blkOffU;
        int blkEnd = blkOff + (int)blkSzU;
        uint subCnt = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(blkOff, 4));
        uint fileCnt = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(blkOff + 4, 4));

        ulong tableBytes = 8UL + (ulong)subCnt * 8UL + (ulong)fileCnt * FileEntryBytes;
        if (tableBytes > blkSzU)
            return;

        int dirStart = blkOff + 8;
        int fileStart = dirStart + (int)subCnt * 8;
        int strStart = fileStart + (int)fileCnt * FileEntryBytes;

        for (uint i = 0; i < subCnt; i++)
        {
            int dOff = dirStart + (int)i * 8;
            uint nameOff = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(dOff, 4));
            uint childBlk = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(dOff + 4, 4));
            if (ReadSafeSegment(data, strStart, blkEnd, nameOff) is not { } seg)
                continue;

            string childRel = string.IsNullOrEmpty(relDir) ? seg : Path.Combine(relDir, seg);
            WalkBlock(data, btOff, btCnt, childBlk, childRel, targetRootFull, targetRootPrefix, visited, depth + 1,
                ref checkedCount, ref repairedCount, ref firstError);
        }

        long maxFt = DateTime.MaxValue.ToFileTimeUtc();
        for (uint i = 0; i < fileCnt; i++)
        {
            int fOff = fileStart + (int)i * FileEntryBytes;
            uint nameOff = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(fOff, 4));
            long writeTime = BinaryPrimitives.ReadInt64LittleEndian(data.Slice(fOff + 8, 8));
            long uncompSize = BinaryPrimitives.ReadInt64LittleEndian(data.Slice(fOff + 16, 8));

            if (writeTime <= 0 || writeTime > maxFt || uncompSize < 0)
                continue;
            if (ReadSafeSegment(data, strStart, blkEnd, nameOff) is not { } seg)
                continue;

            string relPath = string.IsNullOrEmpty(relDir) ? seg : Path.Combine(relDir, seg);
            string target = Path.GetFullPath(Path.Combine(targetRootFull, relPath));
            if (!target.StartsWith(targetRootPrefix, StringComparison.OrdinalIgnoreCase))
                continue;

            try
            {
                if (!File.Exists(target))
                    continue;
                var fi = new FileInfo(target);
                if (fi.Length != uncompSize)
                    continue;

                checkedCount++;
                long currentFt = fi.LastWriteTimeUtc.ToFileTimeUtc();
                if (Math.Abs(currentFt - writeTime) > ToleranceTicks)
                {
                    if ((fi.Attributes & FileAttributes.ReadOnly) != 0)
                        fi.Attributes &= ~FileAttributes.ReadOnly;
                    File.SetLastWriteTimeUtc(target, DateTime.FromFileTimeUtc(writeTime));
                    repairedCount++;
                }
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentOutOfRangeException)
            {
                firstError ??= $"{relPath}: {ex.Message}";
            }
        }
    }

    static string? ReadSafeSegment(ReadOnlySpan<byte> data, int strStart, int blkEnd, uint nameOff)
    {
        if (nameOff >= (uint)(blkEnd - strStart))
            return null;
        int start = strStart + (int)nameOff;
        int relEnd = data.Slice(start, blkEnd - start).IndexOf((byte)0);
        if (relEnd <= 0)
            return null;

        string seg = Encoding.UTF8.GetString(data.Slice(start, relEnd));
        if (seg is "." or ".." || seg.Contains("..") || seg.IndexOfAny(['/', '\\', ':', '\0']) >= 0)
            return null;
        foreach (char c in seg)
        {
            if (char.IsControl(c))
                return null;
        }
        return seg;
    }
}
