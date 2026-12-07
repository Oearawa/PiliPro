# PiliPro

面向 HarmonyOS NEXT 的第三方 Bilibili 客户端，采用独立包名 `com.oearawa.pilipro`，与原版客户端相互独立。

## 核心改动

1. 默认采用 HarmonyOS 原生 AVPlayer 结合外接纹理渲染管线与本地 DASH 回环供流机制，替代 `media_kit` 播放链路，降低高分辨率及高帧率视频播放时的运行功耗与热负载；针对杜比视界等非原生支持封装，保留向 `media_kit` 的自动回退机制以维持格式兼容性。
2. 集成基于本地 HTTP Range 代理的多线程分片传输模块（BTR），支持最高 32 并发分片拉流、音视频独立代理及多节点 CDN 容错切换，提升跨区及高延迟网络环境下的流媒体吞吐效率与起播稳定性。
3. 重构视频卡片与播放详情页之间的一镜到底转场架构，通过在布局阶段实时对齐目标视图坐标系，实现路由进出过程中的连续几何过渡。

## 安装

自 [Releases](https://github.com/Oearawa/PiliPro/releases) 获取最新未签名 `.hap` 文件，自行签名后安装至 HarmonyOS NEXT 设备。

## 致谢

本项目在播放管线、网络传输及页面转场架构上进行了独立重构，谨向以下开源项目致谢：

- [bggRGjQaUbCoE/PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)
- [dev4harmony/PiliPlus](https://github.com/dev4harmony/PiliPlus)
- [MrTangLuyao/Bilibili-thread-ripper](https://github.com/MrTangLuyao/Bilibili-thread-ripper)

## License

[GPL-3.0](LICENSE)
