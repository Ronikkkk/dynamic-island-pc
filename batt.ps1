# Battery of wireless devices connected to the PC (Bluetooth headphones, mice, keyboards; Xbox controllers).
# Prints one JSON line: {"kind":"batt","list":[{"name":"...","pct":80,"type":"headset"}, ...]}
$ErrorActionPreference = 'SilentlyContinue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
$out = New-Object System.Collections.Generic.List[object]
function Esc([string]$s) { return ($s -replace '\\', '\\' -replace '"', '\"' -replace '[\x00-\x1f]', ' ') }
function TypeOf([string]$name, [string]$cls) {
  $n = $name.ToLower()
  if ($n -match 'mouse|mx master|mx anywhere|g pro|deathadder|viper|basilisk|pulsefire') { return 'mouse' }
  if ($n -match 'keyboard|keys|k380|mx keys|craft') { return 'keyboard' }
  if ($n -match 'controller|gamepad|xbox|dualsense|dualshock|joy-con|pro controller') { return 'gamepad' }
  if ($n -match 'pen|stylus') { return 'pen' }
  if ($n -match 'speaker|jbl charge|jbl flip|jbl go|boombox|soundcore motion|srs-|marshall') { return 'speaker' }
  return 'headset'
}
# --- Any device that reports battery to Windows (Bluetooth headphones / mice / keyboards) ---
# Read straight from SetupAPI: property {104EA319-6EE2-4701-BD47-8DDBF425BBE5} 2 is what Settings > Bluetooth shows.
$diag = New-Object System.Collections.Generic.List[string]
try {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public class IslandBat {
  [StructLayout(LayoutKind.Sequential)] struct DEVINFO { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [StructLayout(LayoutKind.Sequential)] struct PKEY { public Guid fmtid; public uint pid; public PKEY(string g, uint p) { fmtid = new Guid(g); pid = p; } }
  [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr SetupDiGetClassDevsW(IntPtr guid, string enumerator, IntPtr hwnd, int flags);
  [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiEnumDeviceInfo(IntPtr set, int idx, ref DEVINFO d);
  [DllImport("setupapi.dll", SetLastError = true)] static extern bool SetupDiGetDevicePropertyW(IntPtr set, ref DEVINFO d, ref PKEY key, out uint type, byte[] buf, int size, out int req, int flags);
  [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
  static PKEY K_BAT = new PKEY("104EA319-6EE2-4701-BD47-8DDBF425BBE5", 2);
  static PKEY K_NAME = new PKEY("a45c254e-df1c-4efd-8020-67d146a850e0", 14);
  static PKEY K_DESC = new PKEY("a45c254e-df1c-4efd-8020-67d146a850e0", 2);
  static PKEY K_CONT = new PKEY("8c7ed206-3f8a-4827-b3ab-ae9e1faefc6c", 2);
  static PKEY K_INST = new PKEY("78c34fc8-104a-4aca-9ea4-524d52996e57", 256);
  static byte[] Get(IntPtr set, ref DEVINFO d, PKEY k, out uint type) {
    int req; byte[] b = new byte[512];
    if (!SetupDiGetDevicePropertyW(set, ref d, ref k, out type, b, b.Length, out req, 0)) return null;
    var r = new byte[req]; Array.Copy(b, r, Math.Min(req, b.Length)); return r;
  }
  static string Str(IntPtr set, ref DEVINFO d, PKEY k) { uint t; var b = Get(set, ref d, k, out t); if (b == null || t != 0x12) return ""; return Encoding.Unicode.GetString(b).TrimEnd('\0'); }
  static string Cont(IntPtr set, ref DEVINFO d) { uint t; var b = Get(set, ref d, K_CONT, out t); if (b == null || b.Length < 16) return ""; return new Guid(b).ToString(); }
  // returns lines: "name\tpct\tinstanceId\tcontainer"
  public static string[] Scan(bool presentOnly) {
    var res = new List<string>();
    var mainName = new Dictionary<string, string>();
    var found = new List<string[]>();
    IntPtr set = SetupDiGetClassDevsW(IntPtr.Zero, null, IntPtr.Zero, 0x4 | (presentOnly ? 0x2 : 0));
    if (set == IntPtr.Zero || set == new IntPtr(-1)) return res.ToArray();
    try {
      var d = new DEVINFO(); d.cbSize = Marshal.SizeOf(typeof(DEVINFO));
      for (int i = 0; SetupDiEnumDeviceInfo(set, i, ref d); i++) {
        string inst = Str(set, ref d, K_INST);
        if (inst.StartsWith("BTHENUM\\DEV_", StringComparison.OrdinalIgnoreCase) || inst.StartsWith("BTHLE\\DEV_", StringComparison.OrdinalIgnoreCase)) {
          string c0 = Cont(set, ref d), n0 = Str(set, ref d, K_NAME);
          if (c0.Length > 0 && n0.Length > 0) mainName[c0] = n0;
        }
        uint t; var b = Get(set, ref d, K_BAT, out t);
        if (b == null || b.Length < 1) continue;
        int pct = b[0];
        string name = Str(set, ref d, K_NAME); if (name.Length == 0) name = Str(set, ref d, K_DESC);
        found.Add(new string[] { name, pct.ToString(), inst, Cont(set, ref d) });
      }
    } finally { SetupDiDestroyDeviceInfoList(set); }
    foreach (var f in found) {
      string nm = f[3].Length > 0 && mainName.ContainsKey(f[3]) ? mainName[f[3]] : f[0];
      res.Add(nm + "\t" + f[1] + "\t" + f[2] + "\t" + f[3]);
    }
    return res.ToArray();
  }
}
'@
  $seen = @{}
  foreach ($ln in [IslandBat]::Scan($true)) {
    $f = $ln -split "`t"
    $name = ($f[0] -replace '\s+(Hands-Free.*|Stereo|Avrcp Transport|A2DP.*|AG Audio)$', '').Trim()
    $pct = [int]$f[1]
    $diag.Add('bat:' + $name + '|' + (($f[2] -split '\\')[0]) + '|' + $pct)
    if ($pct -le 0 -or $pct -gt 100) { continue }
    $key = if ($f[3]) { $f[3] } else { $name }
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = 1
    $out.Add(@{ name = $name; pct = $pct; type = (TypeOf $name '') })
  }
  if ($out.Count -eq 0) { foreach ($ln in [IslandBat]::Scan($false)) { $diag.Add('notpresent:' + $ln.Replace("`t", '|')) } }
} catch { $diag.Add('err:' + $_.Exception.Message) }
# --- Xbox / XInput controllers ---
try {
  Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class IslandXin {
  [StructLayout(LayoutKind.Sequential)] public struct BAT { public byte Type; public byte Level; }
  [DllImport("xinput1_4.dll")] public static extern int XInputGetBatteryInformation(int user, byte devType, out BAT info);
}
'@
  for ($i = 0; $i -lt 4; $i++) {
    $info = New-Object IslandXin+BAT
    if ([IslandXin]::XInputGetBatteryInformation($i, 0, [ref]$info) -ne 0) { continue }
    if ($info.Type -ne 2 -and $info.Type -ne 3) { continue }   # 2 alkaline, 3 NiMH; wired/disconnected skipped
    $pct = @(5, 35, 65, 100)[[Math]::Min(3, [int]$info.Level)]
    $out.Add(@{ name = 'Xbox Controller' + $(if ($i -gt 0) { ' ' + ($i + 1) } else { '' }); pct = $pct; type = 'gamepad' })
  }
} catch { }
$items = foreach ($o in $out) { '{"name":"' + (Esc $o.name) + '","pct":' + $o.pct + ',"type":"' + $o.type + '"}' }
$dg = ($diag | ForEach-Object { '"' + (Esc $_) + '"' }) -join ','
[Console]::Out.WriteLine('{"kind":"batt","list":[' + ($items -join ',') + '],"diag":[' + $dg + ']}')
