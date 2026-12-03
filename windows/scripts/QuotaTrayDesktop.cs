using System;
using System.Runtime.InteropServices;
using System.IO;
using Microsoft.Win32.SafeHandles;
using System.Collections.Generic;
using Accessibility;

public static class DesktopMouse {
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flag, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string className, string title);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr handle);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr handle, IntPtr after, int x, int y, int width, int height, uint flags);

    [StructLayout(LayoutKind.Sequential)]
    private struct FileIdentity {
        public ulong Volume;
        public ulong Low;
        public ulong High;
    }
    [DllImport("kernel32.dll", SetLastError=true)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle handle, int kind, out FileIdentity result, uint size);

    public static string FileIdentifier(string path) {
        using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) {
            FileIdentity id;
            if (!GetFileInformationByHandleEx(stream.SafeFileHandle, 18, out id, (uint)Marshal.SizeOf(typeof(FileIdentity)))) {
                throw new InvalidOperationException("Could not read the file ID, Win32 error " + Marshal.GetLastWin32Error());
            }
            return string.Format("{0:X16}:{1:X16}:{2:X16}", id.Volume, id.High, id.Low);
        }
    }
}

public static class LegacyTray
{
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr hwnd, WindowProc callback, IntPtr extra);
    [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out IAccessible item);
    [DllImport("oleacc.dll")] static extern int AccessibleChildren(IAccessible parent, int start, int count,
        [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex=2)] object[] children, out int obtained);
    delegate bool WindowProc(IntPtr hwnd, IntPtr extra);

    public sealed class Target
    {
        public string Name;
        public int X;
        public int Y;
        public int Width;
        public int Height;
    }

    public static Target[] Controls(IntPtr hwnd)
    {
        var result = new List<Target>();
        if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd)) return result.ToArray();
        WindowProc visit = (child, extra) =>
        {
            if (!IsWindowVisible(child)) return true;
            var iid = typeof(IAccessible).GUID;
            IAccessible item;
            if (AccessibleObjectFromWindow(child, unchecked((uint)-4), ref iid, out item) >= 0 && item != null)
                Read(item, result, 0);
            return true;
        };
        visit(hwnd, IntPtr.Zero);
        EnumChildWindows(hwnd, visit, IntPtr.Zero);
        return result.ToArray();
    }

    static void Read(IAccessible acc, List<Target> result, int depth)
    {
        if (depth > 4) return;
        try
        {
            Add(acc, 0, result);
            int count = acc.accChildCount;
            if (count < 1 || count > 100) return;
            var children = new object[count];
            int got;
            if (AccessibleChildren(acc, 0, count, children, out got) < 0) return;
            for (int i = 0; i < got; i++)
            {
                var child = children[i] as IAccessible;
                if (child != null) Read(child, result, depth + 1);
                else if (children[i] is int) Add(acc, children[i], result);
            }
        }
        catch (COMException) { }
    }

    static void Add(IAccessible acc, object child, List<Target> result)
    {
        try
        {
            string name = acc.get_accName(child);
            if (String.IsNullOrEmpty(name)) return;
            var state = acc.get_accState(child);
            if (state is int && (((int)state & 0x18000) != 0)) return;
            int x, y, w, h;
            acc.accLocation(out x, out y, out w, out h, child);
            if (w > 0 && h > 0) result.Add(new Target { Name=name, X=x, Y=y, Width=w, Height=h });
        }
        catch (COMException) { }
    }
}
