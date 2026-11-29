using NexusAscension.Launcher.Core;

namespace NexusAscension.Launcher.Tests;

/// <summary>A second server profile for tests that need one besides the built-in ones.</summary>
static class TestProfiles
{
    public const string LanHost = "10.20.30.40";

    public static ServerProfile Lan { get; } = ServerProfiles.OnHost("other", "Other test server", LanHost);
}
