using NexusAscension.Launcher.Api;

// Checks authd's launcher API end to end, the way the launcher uses it: sign-in, a one-time game login, sign-out.
// Secrets are never printed.
//   nexus-ascension-probe [--ascension] <login> <password|-> [api-url=http://127.0.0.1:23180/]
// A password of "-" is read from the first line of stdin, so it stays off the command line.
string[] rest = args.Length > 0 && args[0] == "--ascension" ? args[1..] : args;
if (rest.Length < 2)
{
    Console.Error.WriteLine("usage: nexus-ascension-probe [--ascension] <login> <password|-> [api-url=http://127.0.0.1:23180/]");
    return 1;
}
string login = rest[0];
string password = rest[1] == "-" ? Console.In.ReadLine() ?? "" : rest[1];
Uri api;
try
{
    api = new Uri(rest.Length > 2 ? rest[2] : "http://127.0.0.1:23180/");
}
catch (UriFormatException ex)
{
    Console.Error.WriteLine($"[ascension] {ex.Message}");
    return 1;
}

AscensionAuthClient auth;
try
{
    auth = new AscensionAuthClient(api);
}
catch (ArgumentException ex)
{
    Console.WriteLine($"[ascension] refused — {ex.Message}");
    return 2;
}
using (auth)
{
    var signIn = await auth.SignInAsync(login, password, "nexus-ascension-probe");
    if (signIn.Value is not { } device)
    {
        Console.WriteLine($"[ascension] sign-in FAIL — {signIn.Error}");
        return 2;
    }
    Console.WriteLine($"[ascension] sign-in OK — account {device.AccountName}, device {device.DeviceId}, expires {device.ExpiresAt:u}");
    var launch = await auth.RequestLaunchAsync(device.DeviceId, device.DeviceSecret);
    Console.WriteLine(launch.Value is { } l
        ? $"[ascension] launch OK — game login {l.Login}, one-time password ({l.Password.Length} chars), {l.ExpiresIn} s"
        : $"[ascension] launch FAIL — {launch.Error}");
    bool signedOut = await auth.SignOutAsync(device.DeviceId, device.DeviceSecret);
    Console.WriteLine(signedOut ? "[ascension] sign-out OK" : "[ascension] sign-out FAIL");
    var after = await auth.RequestLaunchAsync(device.DeviceId, device.DeviceSecret);
    Console.WriteLine(after.Revoked
        ? $"[ascension] launch after sign-out refused as expected — {after.Error}"
        : $"[ascension] launch after sign-out NOT refused as revoked — {after.Error ?? "a login was issued"}");
    return launch.Success && signedOut && after.Revoked ? 0 : 2;
}
