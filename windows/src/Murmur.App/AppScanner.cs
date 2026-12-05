using Microsoft.Win32;

namespace Murmur.App;

/// <summary>Reads, never writes, the names of the apps installed on this PC: Start menu shortcuts, the uninstall list, App Paths and the packaged apps. Local only: nothing is sent, logged or kept; page four uses the names once to pick its chips.</summary>
internal static class AppScanner
{
    /// <summary>The Start menu shortcut of each app found there, by shortcut name: what "Open &lt;app&gt;" starts (the same as clicking it in the Start menu). Held in memory only.</summary>
    public static IReadOnlyDictionary<string, string> Links { get; private set; } = new Dictionary<string, string>();

    public static void Forget() => Links = new Dictionary<string, string>();

    public static IReadOnlyList<string> Names()
    {
        var links = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        foreach (var folder in new[] { Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), Environment.GetFolderPath(Environment.SpecialFolder.StartMenu) })
        {
            try { foreach (var file in Directory.EnumerateFiles(Path.Combine(folder, "Programs"), "*.lnk", options)) { var n = Path.GetFileNameWithoutExtension(file); names.Add(n); links.TryAdd(n, file); } }
            catch (Exception) { }
        }
        foreach (var (hive, view) in new[] { (RegistryHive.LocalMachine, RegistryView.Registry64), (RegistryHive.LocalMachine, RegistryView.Registry32), (RegistryHive.CurrentUser, RegistryView.Default) })
        {
            try
            {
                using var root = RegistryKey.OpenBaseKey(hive, view);
                using (var uninstall = root.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall"))
                    foreach (var sub in uninstall?.GetSubKeyNames() ?? [])
                    { using var key = uninstall!.OpenSubKey(sub); if (key?.GetValue("DisplayName") is string name) names.Add(name); }
                using (var paths = root.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\App Paths"))
                    foreach (var sub in paths?.GetSubKeyNames() ?? []) names.Add(Path.GetFileNameWithoutExtension(sub));
            }
            catch (Exception) { }
        }
        try
        {
            using var packages = Registry.CurrentUser.OpenSubKey(@"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages");
            foreach (var sub in packages?.GetSubKeyNames() ?? []) names.Add(sub.Split('_')[0]);
        }
        catch (Exception) { }
        if (File.Exists(Path.Combine(Environment.SystemDirectory, "notepad.exe"))) { names.Add("Notepad"); links.TryAdd("Notepad", Path.Combine(Environment.SystemDirectory, "notepad.exe")); }
        Links = links;
        return names.ToArray();
    }
}
