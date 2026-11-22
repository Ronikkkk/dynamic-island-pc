# Volume mixer bridge for Island: per-app volume via Windows Core Audio (IAudioSessionManager2).
# Reads commands from stdin, one per line:
#   list <rid>          -> prints one JSON line {"kind":"mix","rid":..,"master":..,"mute":..,"apps":[...]}
#   set <id> <0..100>   -> volume of an app (id = process name) or "__master"
#   mute <id> <0|1>
#   exit
param([int]$ParentPid = 0)
$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

[Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixDevEnum {
  [PreserveSig] int EnumAudioEndpoints(int dataFlow, int mask, out IntPtr devices);
  [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMixDev endpoint);
}
[Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixDev {
  [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
}
[Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixEpVol {
  int r1(); int r2(); int r3(); int r4();
  [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid ctx);
  int r5();
  [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
  int r6(); int r7(); int r8(); int r9();
  [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid ctx);
  [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}
[Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixSessMgr2 {
  int s1(); int s2();
  [PreserveSig] int GetSessionEnumerator(out IMixSessEnum e);
}
[Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixSessEnum {
  [PreserveSig] int GetCount(out int count);
  [PreserveSig] int GetSession(int index, out IMixSessCtl2 session);
}
[Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixSessCtl2 {
  [PreserveSig] int GetState(out int state);
  [PreserveSig] int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string name);
  int c1(); int c2(); int c3(); int c4(); int c5(); int c6(); int c7();
  [PreserveSig] int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
  [PreserveSig] int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
  [PreserveSig] int GetProcessId(out uint pid);
  [PreserveSig] int IsSystemSoundsSession();
}
[Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMixSimpleVol {
  [PreserveSig] int SetMasterVolume(float level, ref Guid ctx);
  [PreserveSig] int GetMasterVolume(out float level);
  [PreserveSig] int SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid ctx);
  [PreserveSig] int GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
}
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MixDevEnumCom { }

public class IslandMix {
  class Sess { public string Key; public IMixSimpleVol Vol; public int State; public uint Pid; public bool Sys; }
  static Dictionary<string, string> names = new Dictionary<string, string>();
  static HashSet<string> iconSent = new HashSet<string>();
  static Guid ctx = Guid.Empty;

  static IMixDev Dev() {
    var en = (IMixDevEnum)(new MixDevEnumCom());
    IMixDev dev; Marshal.ThrowExceptionForHR(en.GetDefaultAudioEndpoint(0, 1, out dev));
    return dev;
  }
  static IMixEpVol EpVol(IMixDev dev) {
    Guid iid = typeof(IMixEpVol).GUID; object o;
    Marshal.ThrowExceptionForHR(dev.Activate(ref iid, 23, IntPtr.Zero, out o));
    return (IMixEpVol)o;
  }
  static string KeyOf(string procName) {
    var sb = new StringBuilder();
    foreach (char ch in procName.ToLowerInvariant()) sb.Append(((ch < 128 && char.IsLetterOrDigit(ch)) || ch == '.' || ch == '-') ? ch : '_');
    return sb.ToString();
  }
  static List<Sess> Sessions(IMixDev dev, bool withInactive) {
    var list = new List<Sess>();
    Guid iid = typeof(IMixSessMgr2).GUID; object o;
    if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) != 0 || o == null) return list;
    var mgr = (IMixSessMgr2)o; IMixSessEnum en;
    if (mgr.GetSessionEnumerator(out en) != 0 || en == null) return list;
    int n; en.GetCount(out n);
    for (int i = 0; i < n; i++) {
      IMixSessCtl2 c;
      if (en.GetSession(i, out c) != 0 || c == null) continue;
      int st = 0; c.GetState(out st);
      if (st == 2) continue;
      uint pid = 0; c.GetProcessId(out pid);
      bool sys = c.IsSystemSoundsSession() == 0;
      string key;
      if (sys) key = "sys";
      else {
        if (pid == 0) continue;
        string pn;
        try { pn = Process.GetProcessById((int)pid).ProcessName; } catch { continue; }
        key = KeyOf(pn);
        if (!names.ContainsKey(key)) names[key] = FriendlyName((int)pid, pn);
      }
      var s = new Sess(); s.Key = key; s.Vol = (IMixSimpleVol)c; s.State = st; s.Pid = pid; s.Sys = sys;
      list.Add(s);
    }
    return list;
  }
  static string FriendlyName(int pid, string pn) {
    try {
      var p = Process.GetProcessById(pid);
      string path = p.MainModule.FileName;
      var fv = FileVersionInfo.GetVersionInfo(path);
      string d = (fv.FileDescription ?? "").Trim();
      if (d.Length > 1 && d.Length < 40) return d;
      string pr = (fv.ProductName ?? "").Trim();
      if (pr.Length > 1 && pr.Length < 40) return pr;
    } catch { }
    return pn.Length > 0 ? char.ToUpperInvariant(pn[0]) + pn.Substring(1) : pn;
  }
  static string IconOf(uint pid) {
    try {
      var p = Process.GetProcessById((int)pid);
      using (var ic = Icon.ExtractAssociatedIcon(p.MainModule.FileName))
      using (var bmp = new Bitmap(32, 32))
      using (var g = Graphics.FromImage(bmp)) {
        g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
        g.DrawIcon(ic, new Rectangle(0, 0, 32, 32));
        using (var ms = new MemoryStream()) { bmp.Save(ms, ImageFormat.Png); return Convert.ToBase64String(ms.ToArray()); }
      }
    } catch { return ""; }
  }
  static string Esc(string s) {
    var sb = new StringBuilder();
    foreach (char ch in s ?? "") {
      if (ch == '"' || ch == '\\') sb.Append('\\').Append(ch);
      else if (ch < 32) sb.Append(' ');
      else sb.Append(ch);
    }
    return sb.ToString();
  }
  public static string List(string rid) {
    var sb = new StringBuilder();
    sb.Append("{\"kind\":\"mix\",\"rid\":\"").Append(Esc(rid)).Append("\"");
    try {
      var dev = Dev();
      var ev = EpVol(dev);
      float mv = 0; ev.GetMasterVolumeLevelScalar(out mv);
      bool mm = false; ev.GetMute(out mm);
      sb.Append(",\"master\":").Append((int)Math.Round(mv * 100)).Append(",\"mute\":").Append(mm ? "true" : "false").Append(",\"apps\":[");
      var done = new Dictionary<string, bool>(); bool first = true;
      var all = Sessions(dev, true);
      // active sessions first
      all.Sort((a, b) => (a.State == 1 ? 0 : 1).CompareTo(b.State == 1 ? 0 : 1));
      foreach (var s in all) {
        if (done.ContainsKey(s.Key)) continue;
        done[s.Key] = true;
        float v = 0; s.Vol.GetMasterVolume(out v);
        bool m = false; s.Vol.GetMute(out m);
        if (!first) sb.Append(','); first = false;
        sb.Append("{\"id\":\"").Append(Esc(s.Key)).Append("\",\"name\":\"").Append(Esc(s.Sys ? "" : names[s.Key]))
          .Append("\",\"vol\":").Append((int)Math.Round(v * 100)).Append(",\"mute\":").Append(m ? "true" : "false")
          .Append(",\"active\":").Append(s.State == 1 ? "true" : "false");
        if (!s.Sys && !iconSent.Contains(s.Key)) {
          string ic = IconOf(s.Pid);
          if (ic.Length > 0) { iconSent.Add(s.Key); sb.Append(",\"icon\":\"").Append(ic).Append("\""); }
        }
        sb.Append('}');
      }
      sb.Append(']');
    } catch (Exception e) {
      sb.Append(",\"err\":\"").Append(Esc(e.Message)).Append("\"");
    }
    sb.Append('}');
    return sb.ToString();
  }
  public static string Master(string rid) {
    var sb = new StringBuilder();
    sb.Append("{\"kind\":\"mix\",\"rid\":\"").Append(Esc(rid)).Append("\"");
    try {
      var ev = EpVol(Dev());
      float mv = 0; ev.GetMasterVolumeLevelScalar(out mv);
      bool mm = false; ev.GetMute(out mm);
      sb.Append(",\"master\":").Append((int)Math.Round(mv * 100)).Append(",\"mute\":").Append(mm ? "true" : "false");
    } catch (Exception e) { sb.Append(",\"err\":\"").Append(Esc(e.Message)).Append("\""); }
    sb.Append('}');
    return sb.ToString();
  }
  public static void SetVol(string key, int pct) {
    float f = Math.Max(0, Math.Min(100, pct)) / 100f;
    var dev = Dev();
    if (key == "__master") {
      var ev = EpVol(dev); ev.SetMasterVolumeLevelScalar(f, ref ctx);
      if (pct > 0) ev.SetMute(false, ref ctx);
      return;
    }
    foreach (var s in Sessions(dev, true)) {
      if (s.Key != key) continue;
      s.Vol.SetMasterVolume(f, ref ctx);
      if (pct > 0) s.Vol.SetMute(false, ref ctx);
    }
  }
  public static void SetMute(string key, bool mute) {
    var dev = Dev();
    if (key == "__master") { EpVol(dev).SetMute(mute, ref ctx); return; }
    foreach (var s in Sessions(dev, true)) if (s.Key == key) s.Vol.SetMute(mute, ref ctx);
  }
  public static void Forget() { iconSent.Clear(); }
}
'@

$n = 0
while ($true) {
  $line = [Console]::In.ReadLine()
  if ($line -eq $null -or $line -eq 'exit') { break }
  $p = $line.Trim().Split(' ')
  try {
    switch ($p[0]) {
      'list'   { [Console]::Out.WriteLine([IslandMix]::List($(if ($p.Length -gt 1) { $p[1] } else { '' }))); [Console]::Out.Flush() }
      'master' { [Console]::Out.WriteLine([IslandMix]::Master($(if ($p.Length -gt 1) { $p[1] } else { '' }))); [Console]::Out.Flush() }
      'set'    { [IslandMix]::SetVol($p[1], [int]$p[2]) }
      'mute'   { [IslandMix]::SetMute($p[1], ($p[2] -eq '1')) }
      'icons'  { [IslandMix]::Forget() }
    }
  } catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    if ($p[0] -eq 'list' -or $p[0] -eq 'master') { [Console]::Out.WriteLine('{"kind":"mix","rid":"' + $p[1] + '","err":"fail"}'); [Console]::Out.Flush() }
  }
  $n++
  if (($n % 40) -eq 0) { [GC]::Collect() }
  if ($ParentPid -gt 0 -and ($n % 20) -eq 0) {
    if (-not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { break }
  }
}
