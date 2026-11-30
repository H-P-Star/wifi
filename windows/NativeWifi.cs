using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace WifiOwn {
    public sealed class HostedStatus {
        public int State;
        public Guid PrivateAdapterId;
        public uint Clients;
    }

    // Uses an application-owned WLAN handle. Never force-stops other users.
    public static class NativeWifi {
        private static IntPtr handle = IntPtr.Zero;
        private static bool usingNetwork;
        [StructLayout(LayoutKind.Sequential)]
        private struct Settings {
            public uint SsidLength;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] Ssid;
            public uint MaxPeers;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct StatusHeader {
            public int State;
            public Guid DeviceId;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 6)] public byte[] Bssid;
            public int PhyType;
            public uint Frequency;
            public uint PeerCount;
        }
        [DllImport("wlanapi.dll")] private static extern uint WlanOpenHandle(uint version, IntPtr reserved, out uint negotiated, out IntPtr client);
        [DllImport("wlanapi.dll")] private static extern uint WlanCloseHandle(IntPtr client, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern void WlanFreeMemory(IntPtr memory);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkInitSettings(IntPtr client, out int reason, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkSetProperty(IntPtr client, int opcode, uint size, IntPtr data, out int reason, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkSetSecondaryKey(IntPtr client, uint size, byte[] key, [MarshalAs(UnmanagedType.Bool)] bool passphrase, [MarshalAs(UnmanagedType.Bool)] bool persistent, out int reason, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkStartUsing(IntPtr client, out int reason, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkStopUsing(IntPtr client, out int reason, IntPtr reserved);
        [DllImport("wlanapi.dll")] private static extern uint WlanHostedNetworkQueryStatus(IntPtr client, out IntPtr status, IntPtr reserved);

        private static void Check(uint code, string operation, int reason) {
            if (code != 0) throw new InvalidOperationException(operation + ": " + new Win32Exception((int)code).Message + " (Win32=" + code + ", WLAN reason=" + reason + ")");
        }
        private static void Open() {
            if (handle != IntPtr.Zero) return;
            uint version;
            Check(WlanOpenHandle(2, IntPtr.Zero, out version, out handle), "WlanOpenHandle", 0);
        }
        public static HostedStatus Query() {
            Open();
            IntPtr memory;
            Check(WlanHostedNetworkQueryStatus(handle, out memory, IntPtr.Zero), "QueryStatus", 0);
            try {
                StatusHeader s = (StatusHeader)Marshal.PtrToStructure(memory, typeof(StatusHeader));
                return new HostedStatus { State = s.State, PrivateAdapterId = s.State == 0 ? Guid.Empty : s.DeviceId, Clients = s.State == 2 ? s.PeerCount : 0 };
            } finally { WlanFreeMemory(memory); }
        }
        public static void Start(string ssid, string password) {
            Open();
            if (Query().State == 2) throw new InvalidOperationException("Hosted Network is already active. Stop its current owner before starting WifiOwn.");
            byte[] ssidBytes = Encoding.UTF8.GetBytes(ssid);
            if (ssidBytes.Length < 1 || ssidBytes.Length > 32) throw new ArgumentException("SSID must be 1-32 UTF-8 bytes.");
            if (password.Length < 8 || password.Length > 63) throw new ArgumentException("Password must be 8-63 ASCII characters.");
            foreach (char c in password) if (c < 32 || c > 126) throw new ArgumentException("Password must contain printable ASCII characters only.");
            int reason;
            Check(WlanHostedNetworkInitSettings(handle, out reason, IntPtr.Zero), "InitSettings", reason);
            IntPtr enabled = Marshal.AllocHGlobal(4);
            try {
                Marshal.WriteInt32(enabled, 1);
                Check(WlanHostedNetworkSetProperty(handle, 3, 4, enabled, out reason, IntPtr.Zero), "EnableHostedNetwork", reason);
            } finally { Marshal.FreeHGlobal(enabled); }
            Settings settings = new Settings { SsidLength = (uint)ssidBytes.Length, Ssid = new byte[32], MaxPeers = 8 };
            Array.Copy(ssidBytes, settings.Ssid, ssidBytes.Length);
            int size = Marshal.SizeOf(typeof(Settings));
            IntPtr buffer = Marshal.AllocHGlobal(size);
            try {
                Marshal.StructureToPtr(settings, buffer, false);
                Check(WlanHostedNetworkSetProperty(handle, 0, (uint)size, buffer, out reason, IntPtr.Zero), "SetHostedNetworkSettings", reason);
            } finally { Marshal.FreeHGlobal(buffer); }
            byte[] key = Encoding.ASCII.GetBytes(password + "\0");
            try {
                Check(WlanHostedNetworkSetSecondaryKey(handle, (uint)key.Length, key, true, false, out reason, IntPtr.Zero), "SetSecondaryKey", reason);
            } finally { Array.Clear(key, 0, key.Length); }
            Check(WlanHostedNetworkStartUsing(handle, out reason, IntPtr.Zero), "StartUsing", reason);
            usingNetwork = true;
        }
        public static void Stop() {
            if (handle == IntPtr.Zero) return;
            if (usingNetwork) {
                int reason;
                Check(WlanHostedNetworkStopUsing(handle, out reason, IntPtr.Zero), "StopUsing", reason);
                usingNetwork = false;
            }
        }
        public static void Close() {
            if (handle == IntPtr.Zero) return;
            WlanCloseHandle(handle, IntPtr.Zero);
            handle = IntPtr.Zero;
            usingNetwork = false;
        }
        public static int StatusHeaderSize() { return Marshal.SizeOf(typeof(StatusHeader)); }
    }
}
