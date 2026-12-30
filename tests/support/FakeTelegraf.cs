//Passes for Telegraf in the tests, until the installer asks it to install the service. What happens then depends on the
//environment variable FAKE_TELEGRAF: "refuse" fails, and "lock" installs a service whose registry key administrators can't open for writing.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Principal;
using Microsoft.Win32;

static class FakeTelegraf
{
    static int Main(string[] args)
    {
        string command = string.Join(" ", args);
        if (command == "--version") { Console.WriteLine("Telegraf 1.41.0"); return 0; }
        if (command.StartsWith("config check")) { return 0; }
        if (!command.EndsWith("service install --auto-restart") || Environment.GetEnvironmentVariable("FAKE_TELEGRAF") != "lock")
        {
            Console.WriteLine("Refused by the test.");
            return 1;
        }

        string program = Assembly.GetExecutingAssembly().Location;
        string config = Path.Combine(Path.GetDirectoryName(program), @"config\telegraf.conf");
        ProcessStartInfo start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "sc.exe"),
            "create telegraf start= auto binPath= \"\\\"" + program + "\\\" --config \\\"" + config + "\\\"\"");
        start.UseShellExecute = false;
        using (Process process = Process.Start(start))
        {
            process.WaitForExit();
            if (process.ExitCode != 0) { return 1; }
        }
        SecurityIdentifier administrators = new SecurityIdentifier("S-1-5-32-544");
        using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\telegraf",
            RegistryKeyPermissionCheck.ReadWriteSubTree, RegistryRights.ReadPermissions | RegistryRights.ChangePermissions))
        {
            RegistrySecurity acl = key.GetAccessControl(AccessControlSections.Access);
            acl.AddAccessRule(new RegistryAccessRule(administrators, RegistryRights.CreateSubKey, AccessControlType.Deny));
            key.SetAccessControl(acl);
        }
        return 0;
    }
}
