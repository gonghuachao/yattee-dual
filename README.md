# Yattee Dual · iPad 中英双字幕版

基于 Yattee 2，要求 iPadOS 18 或更高。播放 YouTube 视频时，默认在底部显示英文、顶部显示简体中文。可在播放器的字幕菜单分别选择或关闭两条字幕，在「设置 → 播放 → 字幕外观」修改默认语言和样式。可选语言取决于 Invidious 或 Piped 为该视频返回的字幕。

## 安装与更新

在 AltStore Classic 的 Sources 中添加下面的地址，然后安装 **Yattee Dual**。官方 Yattee 可与本版同时使用。

```text
https://github.com/gonghuachao/yattee-dual/releases/latest/download/altstore.json
```

SponsorBlock 按视频获取社区提交的片段，同次运行内复用缓存。后端实例的服务端更新由实例维护者部署。每周一 09:17 UTC 自动检查官方 main，有新提交且能无冲突合并时，会构建新的 IPA。iPad 测试通过后发布到同一来源，合并冲突或 iPad 验证失败时保留当前发布版。在 AltStore 看到新版时点 Update 即可。免费账号使用 AltServer 续签当前安装，iCloud 同步依赖签名权限。

项目保留上游源码和 AGPL-3.0 许可证。每个发布版本的标签对应构建它的源码。[上游 Yattee](https://github.com/yattee/yattee) · [发布记录](https://github.com/gonghuachao/yattee-dual/releases)

## Features

* Native user interface built with [SwiftUI](https://developer.apple.com/swiftui/) with customization settings
* Player queue and history
* Player component with custom controls, gestures and support for 4K playback
* Fullscreen, Picture in Picture and background audio playback
* [SponsorBlock](https://sponsor.ajay.app/), configurable categories to skip
* [Automation](https://docs.yattee.stream/docs/app/automation) with the `yattee-dual://` URL scheme, x-callback-url, Shortcuts and Siri

## License

Yattee and its components is shared on [AGPL v3](https://www.gnu.org/licenses/agpl-3.0.en.html) license.
