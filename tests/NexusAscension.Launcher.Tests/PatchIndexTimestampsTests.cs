using System.Buffers.Binary;
using System.Text;
using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

public class PatchIndexTimestampsTests
{
    static readonly DateTime SampleTime = new DateTime(2018, 9, 17, 23, 24, 43, DateTimeKind.Utc).AddTicks(7457481);

    [Fact]
    public void Repairs_Drifted_Timestamps_And_Skips_Size_Mismatch()
    {
        using var dir = new TempDir();
        string patchDir = dir.Sub("Patch");
        string clientDir = dir.Sub("Client64");
        string subDir = Path.Combine(clientDir, "Sub");
        Directory.CreateDirectory(subDir);

        string exePath = Path.Combine(clientDir, "WildStar64.exe");
        string subPath = Path.Combine(subDir, "helper.dll");
        string wrongSizePath = Path.Combine(clientDir, "mismatch.dll");
        File.WriteAllBytes(exePath, new byte[120]);
        File.WriteAllBytes(subPath, new byte[45]);
        File.WriteAllBytes(wrongSizePath, new byte[10]);

        long ftExe = SampleTime.ToFileTimeUtc();
        long ftSub = SampleTime.AddDays(-6).ToFileTimeUtc();
        long ftMismatch = SampleTime.ToFileTimeUtc();

        // Drift timestamps by -9 hours (ZIP local time) and +5 years
        File.SetLastWriteTimeUtc(exePath, SampleTime.AddHours(-9));
        File.SetLastWriteTimeUtc(subPath, SampleTime.AddYears(5));
        File.SetLastWriteTimeUtc(wrongSizePath, SampleTime.AddHours(-9));

        byte[] idx = BuildIndex(
            files: [("WildStar64.exe", ftExe, 120), ("mismatch.dll", ftMismatch, 999)],
            subdirs: [("Sub", [("helper.dll", ftSub, 45)])]);
        File.WriteAllBytes(Path.Combine(patchDir, "Client64.index"), idx);

        TimestampRepairResult first = PatchIndexTimestamps.Repair(dir.Path);
        Assert.Null(first.Warning);
        Assert.Equal(2, first.Checked);
        Assert.Equal(2, first.Repaired);
        Assert.Equal(ftExe, File.GetLastWriteTimeUtc(exePath).ToFileTimeUtc());
        Assert.Equal(ftSub, File.GetLastWriteTimeUtc(subPath).ToFileTimeUtc());
        // Size-mismatched file must remain untouched
        Assert.NotEqual(ftMismatch, File.GetLastWriteTimeUtc(wrongSizePath).ToFileTimeUtc());

        // Second pass should be a no-op
        TimestampRepairResult second = PatchIndexTimestamps.Repair(dir.Path);
        Assert.Null(second.Warning);
        Assert.Equal(2, second.Checked);
        Assert.Equal(0, second.Repaired);
    }

    [Fact]
    public void Ignores_Traversal_And_Corrupt_Index_Files()
    {
        using var dir = new TempDir();
        string patchDir = dir.Sub("Patch");
        dir.Sub("Client64");
        string outside = Path.Combine(dir.Path, "outside.txt");
        File.WriteAllBytes(outside, new byte[12]);
        DateTime orig = new(2025, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(outside, orig);

        byte[] traversalIdx = BuildIndex(files: [("../outside.txt", SampleTime.ToFileTimeUtc(), 12)], subdirs: []);
        File.WriteAllBytes(Path.Combine(patchDir, "Client64.index"), traversalIdx);
        File.WriteAllBytes(Path.Combine(patchDir, "Patch.index"), [1, 2, 3, 4]); // truncated/corrupt

        TimestampRepairResult r = PatchIndexTimestamps.Repair(dir.Path);
        Assert.Null(r.Warning);
        Assert.Equal(0, r.Checked);
        Assert.Equal(0, r.Repaired);
        Assert.Equal(orig, File.GetLastWriteTimeUtc(outside));
    }

    internal static byte[] BuildIndex(
        (string Name, long FileTime, long Size)[] files,
        (string Name, (string Name, long FileTime, long Size)[] Files)[] subdirs, uint build = 16042)
    {
        // Blocks: 0 = XDIA header, 1 = root dir, 2..N = subdirs
        byte[] rootBlk = BuildDirBlock(files, subdirs.Select((s, i) => (s.Name, (uint)(2 + i))).ToArray());
        var blocks = new List<byte[]>
        {
            BuildXdiaHeader(build, 1),
            rootBlk,
        };
        foreach (var (_, subFiles) in subdirs)
            blocks.Add(BuildDirBlock(subFiles, []));

        const int headerSize = 0x260;
        int dataPos = headerSize;
        var entries = new (ulong Off, ulong Sz)[blocks.Count];
        for (int i = 0; i < blocks.Count; i++)
        {
            entries[i] = ((ulong)dataPos, (ulong)blocks[i].Length);
            dataPos += blocks[i].Length;
        }

        int btOff = dataPos;
        byte[] result = new byte[btOff + blocks.Count * 16];
        BinaryPrimitives.WriteUInt32LittleEndian(result.AsSpan(0, 4), 0x5041434Bu); // KCAP
        BinaryPrimitives.WriteUInt32LittleEndian(result.AsSpan(4, 4), 1);
        BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(0x208, 8), (ulong)result.Length);
        BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(0x218, 8), (ulong)btOff);
        BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(0x220, 8), (ulong)blocks.Count);
        BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(0x228, 8), 0); // aidx block index

        for (int i = 0; i < blocks.Count; i++)
        {
            blocks[i].CopyTo(result, (int)entries[i].Off);
            BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(btOff + i * 16, 8), entries[i].Off);
            BinaryPrimitives.WriteUInt64LittleEndian(result.AsSpan(btOff + i * 16 + 8, 8), entries[i].Sz);
        }
        return result;
    }

    static byte[] BuildXdiaHeader(uint build, uint rootBlk)
    {
        byte[] b = new byte[16];
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(0, 4), 0x41494458u); // XDIA
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(4, 4), 1);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(8, 4), build);
        BinaryPrimitives.WriteUInt32LittleEndian(b.AsSpan(12, 4), rootBlk);
        return b;
    }

    static byte[] BuildDirBlock((string Name, long FileTime, long Size)[] files, (string Name, uint BlockIdx)[] subdirs)
    {
        using var strs = new MemoryStream();
        var subOffs = new uint[subdirs.Length];
        for (int i = 0; i < subdirs.Length; i++)
        {
            subOffs[i] = (uint)strs.Position;
            strs.Write(Encoding.UTF8.GetBytes(subdirs[i].Name));
            strs.WriteByte(0);
        }
        var fileOffs = new uint[files.Length];
        for (int i = 0; i < files.Length; i++)
        {
            fileOffs[i] = (uint)strs.Position;
            strs.Write(Encoding.UTF8.GetBytes(files[i].Name));
            strs.WriteByte(0);
        }

        byte[] strBytes = strs.ToArray();
        int total = 8 + subdirs.Length * 8 + files.Length * 56 + strBytes.Length;
        byte[] blk = new byte[total];
        BinaryPrimitives.WriteUInt32LittleEndian(blk.AsSpan(0, 4), (uint)subdirs.Length);
        BinaryPrimitives.WriteUInt32LittleEndian(blk.AsSpan(4, 4), (uint)files.Length);

        int pos = 8;
        for (int i = 0; i < subdirs.Length; i++)
        {
            BinaryPrimitives.WriteUInt32LittleEndian(blk.AsSpan(pos, 4), subOffs[i]);
            BinaryPrimitives.WriteUInt32LittleEndian(blk.AsSpan(pos + 4, 4), subdirs[i].BlockIdx);
            pos += 8;
        }
        for (int i = 0; i < files.Length; i++)
        {
            BinaryPrimitives.WriteUInt32LittleEndian(blk.AsSpan(pos, 4), fileOffs[i]);
            BinaryPrimitives.WriteInt64LittleEndian(blk.AsSpan(pos + 8, 8), files[i].FileTime);
            BinaryPrimitives.WriteInt64LittleEndian(blk.AsSpan(pos + 16, 8), files[i].Size);
            BinaryPrimitives.WriteInt64LittleEndian(blk.AsSpan(pos + 24, 8), files[i].Size);
            pos += 56;
        }
        strBytes.CopyTo(blk, pos);
        return blk;
    }
}
