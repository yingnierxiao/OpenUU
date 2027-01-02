namespace OpenUU.HiLinkaNative;

/// <summary>跨输入与采集线程只发布不可变显示器快照，避免大结构赋值发生撕裂。</summary>
internal sealed record HiLinkaDisplay(string Id,nint Handle,int X,int Y,int Width,int Height,double Scale);
