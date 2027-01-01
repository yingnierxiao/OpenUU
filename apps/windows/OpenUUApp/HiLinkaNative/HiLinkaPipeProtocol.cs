using System.Buffers.Binary;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Security.Principal;

namespace OpenUU.HiLinkaNative;

/// <summary>本机 IPC 使用有界长度帧，拒绝截断、超长内容和其他交互会话。</summary>
internal static class HiLinkaPipeProtocol
{
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetNamedPipeClientProcessId(nint pipe, out uint process);

    /// <summary>命名管道权限检查后仍核验客户端进程所在会话。</summary>
    internal static bool ClientInSession(NamedPipeServerStream pipe, int session)
    {
        if (!GetNamedPipeClientProcessId(pipe.SafePipeHandle.DangerousGetHandle(), out uint process)) return false;
        try { using var client = System.Diagnostics.Process.GetProcessById((int)process); return client.SessionId == session; }
        catch (ArgumentException) { return false; }
    }

    /// <summary>先读取有界首帧再取得客户端令牌；Windows 在读取数据前不能可靠执行管道模拟。</summary>
    internal static async Task<byte[]?> ReadAuthenticatedFrame(NamedPipeServerStream pipe, int limit, int session,
        Func<WindowsIdentity, bool> authorize, CancellationToken cancellation)
    {
        byte[] frame = await ReadFrame(pipe, limit, cancellation).ConfigureAwait(false);
        bool accepted = false, transferred = false;
        try
        {
            pipe.RunAsClient(() => { using var identity = WindowsIdentity.GetCurrent(); accepted = authorize(identity); });
            if (accepted && ClientInSession(pipe, session)) { transferred = true; return frame; }
            return null;
        }
        finally { if (!transferred) Array.Clear(frame); }
    }

    /// <summary>帧头是小端无符号长度，先校验再分配。</summary>
    internal static async Task<byte[]> ReadFrame(Stream stream, int limit, CancellationToken cancellation)
    {
        // 同步调用方运行在 STA；协议续体不能回到被等待占用的 UI 上下文。
        var header = new byte[4]; await stream.ReadExactlyAsync(header, cancellation).ConfigureAwait(false);
        int length = BinaryPrimitives.ReadInt32LittleEndian(header);
        if (length < 0 || length > limit) throw new IOException("本机消息长度无效。");
        var data = new byte[length]; await stream.ReadExactlyAsync(data, cancellation).ConfigureAwait(false); return data;
    }

    /// <summary>一条请求严格对应一条响应，不允许把任意读取当成完整消息。</summary>
    internal static async Task WriteFrame(Stream stream, byte[] data, CancellationToken cancellation)
    {
        var header = new byte[4]; BinaryPrimitives.WriteInt32LittleEndian(header, data.Length);
        await stream.WriteAsync(header, cancellation).ConfigureAwait(false); await stream.WriteAsync(data, cancellation).ConfigureAwait(false); await stream.FlushAsync(cancellation).ConfigureAwait(false);
    }

    /// <summary>凭据子协议字符串同样限长，避免本机恶意消息造成分配放大。</summary>
    internal static string ReadString(BinaryReader reader, int limit)
    {
        int size = reader.ReadInt32(); if (size < 0 || size > limit) throw new IOException("本机字段长度无效。");
        var bytes = reader.ReadBytes(size); if (bytes.Length != size) throw new EndOfStreamException();
        return new UTF8Encoding(false, true).GetString(bytes);
    }

    /// <summary>只用于非秘密字段；密码由调用端显式清零缓冲。</summary>
    internal static void WriteString(BinaryWriter writer, string value)
    {
        var bytes = Encoding.UTF8.GetBytes(value); writer.Write(bytes.Length); writer.Write(bytes);
    }
}
