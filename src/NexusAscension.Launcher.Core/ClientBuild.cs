using System.Buffers.Binary;
using System.Reflection.PortableExecutable;
using System.Text;

namespace NexusAscension.Launcher.Core;

/// <summary>Read-only compatibility hints. A missing version is inconclusive.</summary>
internal static class ClientBuild
{
    const uint Supported = 16042;
    static readonly byte[] VersionKey = Encoding.Unicode.GetBytes("VS_VERSION_INFO\0");

    internal static string? Problem(string folder)
    {
        uint? manifest = PatchIndexTimestamps.ReadBuild(Path.Combine(folder, "Patch", "Client64.index"))
            ?? PatchIndexTimestamps.ReadBuild(Path.Combine(folder, "Patch", "Patch.index"));
        uint? executable = ReadExecutable(Path.Combine(folder, GameInstall.ClientDir, GameInstall.ClientExe));
        if (executable is > 0 && executable != Supported)
            return $"WildStar64.exe is build {executable}. Choose a complete WildStar build {Supported} folder.";
        if (manifest is > 0 && manifest != Supported)
            return $"Patch files are build {manifest}. Restore the full WildStar build {Supported}, including Patch.";
        return null;
    }

    // FileVersionInfo does not read native Windows resources on Linux. Inspect the
    // resource section directly, without loading the program or mapping its code.
    internal static uint? ReadExecutable(string path)
    {
        try
        {
            using var stream = File.OpenRead(path);
            if (stream.Length < 64)
                return null;
            using var pe = new PEReader(stream);
            foreach (var section in pe.PEHeaders.SectionHeaders)
            {
                if (section.Name != ".rsrc" || section.SizeOfRawData is <= 0 or > 2 * 1024 * 1024
                    || section.PointerToRawData < 0 || section.PointerToRawData > stream.Length - section.SizeOfRawData)
                    continue;
                byte[] data = new byte[section.SizeOfRawData];
                stream.Position = section.PointerToRawData;
                stream.ReadExactly(data);
                return ResourceBuild(data);
            }
        }
        catch (Exception e) when (e is BadImageFormatException or IOException or UnauthorizedAccessException) { }
        return null;
    }

    internal static uint? ResourceBuild(ReadOnlySpan<byte> data)
    {
        int key = data.IndexOf(VersionKey);
        if (key < 6 || BinaryPrimitives.ReadUInt16LittleEndian(data[(key - 4)..]) != 52)
            return null;
        // VS_FIXEDFILEINFO follows the NUL-terminated key, padded to a DWORD.
        int offset = (key + VersionKey.Length + 3) & ~3;
        if (offset > data.Length - 52 || BinaryPrimitives.ReadUInt32LittleEndian(data[offset..]) != 0xFEEF04BD)
            return null;
        return BinaryPrimitives.ReadUInt16LittleEndian(data[(offset + 12)..]);
    }
}
