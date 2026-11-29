# 会话提醒浮层（Session Status Popup）

平时**完全隐藏**，只在需要你看一眼的时候弹出一张小卡片：会话跑完了、出错了、或者等你确认。点一下就跳到那个会话。不常驻、不占地方、不进 Alt+Tab、不抢焦点。

![提醒浮层](hud-popup.png)

## 安装（Windows）

需要 [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) 和系统自带的 Windows PowerShell 5.1。

```powershell
git clone https://github.com/DZ-as/status-hud.git D:\plugins\status-hud
```

然后在 DSH 里让 agent 执行（路径换成你的克隆位置）：

```
plugin_manager action=install_bundle target="D:\plugins\status-hud"
```

最后**完全重启 DSH 一次**——页面那半边（`client.js`，负责点击跳转）只在启动时进模块图，不重启跳转不生效。

**升级**：`git pull` 后重启 DSH 即可（`hud.ps1` 的改动只要结束 HUD 进程，插件 2 秒内会自动重启它）。
**卸载**：`plugin_manager action=remove_bundle target="@local/session-status-hud"`，再删掉 `%LOCALAPPDATA%\dsh-status-hud\`。

## 什么时候弹

| 场景 | 表现 |
| --- | --- |
| 会话**完成** | 弹卡片，2.5 秒后自动消失 |
| 会话**出错** | 弹卡片（红色），2.5 秒后自动消失 |
| **需要你回答 / 审批** | 弹卡片（琥珀色），**一直停着**，直到你处理完 |
| 点击卡片 | 跳到对应会话并把它置前，卡片消失 |
| 右键点击卡片 | 只关掉这张卡片，不跳转 |
| 有程序全屏（游戏 / 视频） | 不弹，全屏退出后恢复正常 |
| 没有事件时 | 窗口移到屏幕外，**完全不渲染**，不占 CPU |

弹出来的样子：

![提醒浮层](hud-popup.png)

## 配置

`cordis.patch.yml` 里的 `session-status-hud.config`：

| 键 | 默认 | 说明 |
| --- | --- | --- |
| `popup` | `true` | 关掉就彻底不弹 |
| `popupMs` | `2500` | 完成/出错卡片停留多久（等你确认的不受它控制） |
| `position` | `top-center` | 还可选 `top-left` / `top-right` / `bottom-left` / `bottom-right` |
| `gameMode` | `true` | 全屏时是否隐藏 |
| `notifications` | `false` | WinRT 系统通知（和浮层二选一即可） |

## 游戏模式

有程序**全屏**（独占全屏的游戏，或无边框全屏的播放器）时不弹卡片。

判定方式（`hud.ps1` 里的 `HudStatus.Native.CheckFullscreen`）：

1. 取前台窗口的矩形，和它所在显示器的矩形比较——完全覆盖才算全屏；
2. 如果全屏的正是 DSH 自己（进程名含 `Harness`），**不隐藏**。

隐藏方式是**把窗口移到屏幕外**（`Top = -12000`），不是设 `Visibility`：后者会让 WPF 的 `ShowDialog` 返回、整个 HUD 进程退出。

## 平台说明

- **仅 Windows**：渲染层是 PowerShell 5.1 + WPF，通知用 WinRT toast。macOS/Linux 需要重写 `hud.ps1`（Host 半边可复用）。
- 插件会拉起一个 PowerShell 进程绘制浮层，并在 `127.0.0.1` 上注册本地 HTTP 路由（供点击跳转使用），不对外网开放。
- 运行时状态（快照、日志）写在 `%LOCALAPPDATA%\dsh-status-hud\`，不会写进 DSH 安装目录。

## 实现要点

- **事件检测**：会话日志里的 `turn/end`（完成/出错）、`ask_user_question` 工具调用（等待回答）、`approval/request`（等待审批）。
- **延迟**：事件发生后，Host 立即写一个几十字节的 `event.signal`；HUD 每 60ms 盯这个文件，一变就重读快照。实测事件到弹出约 100ms。
- **写盘**：快照用"临时文件 + rename"原子替换，读端用 `FileShare.ReadWrite|Delete` 打开，避免互相阻塞；rename 失败时退回原地写，并保证失败不记录"已发布"标记。

## 历史

早期版本是屏幕顶部一条常驻细条（悬停展开面板）。用下来常驻信息没什么价值，改成了现在这种"只在需要时出现"的提醒模式；旧实现的代码在 git 历史里（`git log` 搜 `popup`）。
