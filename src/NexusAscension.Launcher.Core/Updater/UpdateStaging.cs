using System.IO.Compression;

namespace NexusAscension.Launcher.Core.Updater;

/// <summary>Unpacks a verified update zip into a staging folder, refusing anything that could write outside it.</summary>
public static class UpdateStaging
{
    public const long MaxExtractedBytes = 1024L * 1024 * 1024;
    public const int MaxEntries = 5000;

    /// <summary>Staging folders and partial downloads start with this, so start-up can sweep what a crash left.</summary>
    public const string Prefix = ".update-";

    public static string StagingDir(string launcherDir, string version) => Path.Combine(launcherDir, $"{Prefix}{version}");

    /// <summary>
    /// Extracts <paramref name="zipPath"/> into <paramref name="stagingDir"/> (emptied first). Entries with absolute
    /// paths, drive letters, <c>..</c> segments or a path that resolves outside the folder are refused, and so is a zip
    /// that unpacks to more than <paramref name="maxBytes"/>. Null on success; otherwise why not, and the folder is gone.
    /// </summary>
    public static string? Extract(string zipPath, string stagingDir, long maxBytes = MaxExtractedBytes)
    {
        try
        {
            if (Directory.Exists(stagingDir))
                Directory.Delete(stagingDir, recursive: true);
            Directory.CreateDirectory(stagingDir);
            string root = Path.GetFullPath(stagingDir);
            string rootWithSep = root + Path.DirectorySeparatorChar;

            using ZipArchive zip = ZipFile.OpenRead(zipPath);
            if (zip.Entries.Count > MaxEntries)
                return Fail(stagingDir, "the update has too many files");
            long declared = 0;
            foreach (ZipArchiveEntry e in zip.Entries)
                declared += e.Length;
            if (declared > maxBytes)
                return Fail(stagingDir, "the update is too large to unpack");

            long written = 0;
            foreach (ZipArchiveEntry entry in zip.Entries)
            {
                string name = entry.FullName.Replace('\\', '/');
                if (name.Length == 0 || name.StartsWith('/') || name.Contains(':') || name.Split('/').Contains(".."))
                    return Fail(stagingDir, "the update has an unsafe file path");
                string target = Path.GetFullPath(Path.Combine(root, name));
                if (!target.StartsWith(rootWithSep, StringComparison.Ordinal))
                    return Fail(stagingDir, "the update has an unsafe file path");
                if (name.EndsWith('/'))
                {
                    Directory.CreateDirectory(target);
                    continue;
                }
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                using Stream src = entry.Open();
                using var dst = new FileStream(target, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                var buffer = new byte[81920];
                int n;
                while ((n = src.Read(buffer, 0, buffer.Length)) > 0)
                {
                    written += n;
                    if (written > maxBytes)
                        return Fail(stagingDir, "the update is too large to unpack");
                    dst.Write(buffer, 0, n);
                }
            }
            return null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return Fail(stagingDir, ex is InvalidDataException ? "the update isn't a valid zip" : "the update couldn't be unpacked");
        }
    }

    static string Fail(string dir, string why)
    {
        try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return why;
    }
}
