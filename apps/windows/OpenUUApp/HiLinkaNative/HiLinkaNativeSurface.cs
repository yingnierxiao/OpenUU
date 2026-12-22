using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using Size = System.Windows.Size;
using Brushes = System.Windows.Media.Brushes;
using HorizontalAlignment = System.Windows.HorizontalAlignment;

namespace OpenUU.HiLinkaNative;

/// <summary>将已有视频与输入控件挂到 Tauri HWND，工具栏和窗口由 HTML 管理。</summary>
internal sealed class HiLinkaNativeSurface : IDisposable
{
    private HwndSource? _source;
    private readonly Grid _input;
    private readonly Border _root;
    private nint _parent;
    private int _width;
    private int _height;

    internal HiLinkaNativeSurface(Grid input)
    {
        _input = input;
        _root = new Border { Background = Brushes.Black, Child = input, ClipToBounds = true };
        input.HorizontalAlignment = HorizontalAlignment.Center;
        input.VerticalAlignment = VerticalAlignment.Center;
    }

    internal object Update(nint parent, JsonElement rect, Size logical)
    {
        if (parent == 0 || !IsWindow(parent) || !GetClientRect(parent, out var client))
            throw new InvalidOperationException("无效的画面宿主窗口。");
        var x = Fraction(rect, "x"); var y = Fraction(rect, "y");
        var width = Fraction(rect, "width"); var height = Fraction(rect, "height");
        if (width <= 0 || height <= 0 || x + width > 1.000001 || y + height > 1.000001)
            throw new InvalidOperationException("画面区域越界。");
        int left = (int)Math.Round(client.Right * x), top = (int)Math.Round(client.Bottom * y);
        _width = Math.Max(1, (int)Math.Round(client.Right * width));
        _height = Math.Max(1, (int)Math.Round(client.Bottom * height));
        if (_source != null && _parent != parent) Detach();
        if (_source == null)
        {
            _parent = parent;
            var options = new HwndSourceParameters("HiLinka remote video") {
                ParentWindow = parent, WindowStyle = unchecked((int)0x50000000),
                PositionX = left, PositionY = top, Width = _width, Height = _height };
            _source = new HwndSource(options) { RootVisual = _root };
        }
        if (!SetWindowPos(_source.Handle, 0, left, top, _width, _height, 0x0040 | 0x0010))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        Fit(logical);
        return new { parent_size = new[] { client.Right,client.Bottom }, surface = new[] { left,top,_width,_height } };
    }

    internal nint Handle => _source?.Handle ?? 0;

    internal void Fit(Size logical)
    {
        if (_source == null) return;
        var transform = _source.CompositionTarget?.TransformFromDevice ?? Matrix.Identity;
        var available = transform.Transform(new Vector(_width,_height));
        double scale = Math.Min(available.X / Math.Max(1,logical.Width), available.Y / Math.Max(1,logical.Height));
        _root.Width = available.X; _root.Height = available.Y;
        _input.Width = logical.Width * scale; _input.Height = logical.Height * scale;
        _root.Measure(new Size(available.X,available.Y));
        _root.Arrange(new Rect(0,0,available.X,available.Y));
        _root.UpdateLayout();
    }

    internal void Focus(bool focused)
    {
        if (focused && _source != null) { SetFocus(_source.Handle); _input.Focus(); }
    }

    internal void Detach()
    {
        if (_source == null) return;
        _source.RootVisual = null; _source.Dispose(); _source = null; _parent = 0;
    }
    public void Dispose() => Detach();

    private static double Fraction(JsonElement value,string field) {
        double result = value.GetProperty(field).GetDouble();
        if (!double.IsFinite(result) || result < 0 || result > 1) throw new InvalidOperationException("无效画面比例。");
        return result;
    }
    [StructLayout(LayoutKind.Sequential)] private struct NativeRect { public int Left,Top,Right,Bottom; }
    [DllImport("user32.dll")] private static extern bool IsWindow(nint window);
    [DllImport("user32.dll")] private static extern bool GetClientRect(nint window,out NativeRect rect);
    [DllImport("user32.dll",SetLastError=true)] private static extern bool SetWindowPos(nint window,nint after,int x,int y,int width,int height,uint flags);
    [DllImport("user32.dll")] private static extern nint SetFocus(nint window);
}
