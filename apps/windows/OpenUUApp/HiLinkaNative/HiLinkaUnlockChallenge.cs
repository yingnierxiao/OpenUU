namespace OpenUU.HiLinkaNative;

/// <summary>一次性解锁授权绑定当前登录用户和锁屏代际，校验后无论成功与否均消费。</summary>
internal sealed class HiLinkaUnlockChallenge
{
    internal string Value { get; private set; } = "";
    private string _user = "";
    private long _expires;

    /// <summary>只有用户明确请求解锁状态时才生成挑战，心跳不续期。</summary>
    internal string Issue(string user, long now)
    {
        Value = Guid.NewGuid().ToString("N"); _user = user; _expires = now + 30_000;
        return Value;
    }

    /// <summary>消费当前挑战，阻止跨用户、超时和重复提交。</summary>
    internal bool Consume(string value, string user, long now)
    {
        bool valid = value.Length > 0 && value == Value && user == _user && now < _expires;
        Clear(); return valid;
    }

    /// <summary>断开、撤权和锁屏状态变化时立即撤销。</summary>
    internal void Clear() { Value = ""; _user = ""; _expires = 0; }
}
