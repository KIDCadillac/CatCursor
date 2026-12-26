# AI 专属三花猫（本地实验）
本地实验基于已经验收的自然三花版 R2，未上传原项目 PR。菜单栏「AI 专属光标（实验）」开启时，保留正常系统指针；自己的鼠标操作不会驱动猫猫，只有显式标记出现猫咪，8 秒无更新自动隐藏。取消该选项则恢复普通跟随模式。
 
本工具只是可视化，不向应用发送输入，不记录键盘或物理鼠标轨迹、不使用网络、不改变 Computer Use 的权限。真实操作必须继续用正常授权的 Computer Use。

在已授权的 Mac 任务中，先取得目标应用截图、确认坐标和应用 bundle ID。标记与真实点击分开：

```sh
CAT="$HOME/Applications/猫猫光标.app/Contents/MacOS/CatCursor"
"$CAT" --ai-window-point com.apple.calculator 392 638 460 816 left
# 然后使用 Computer Use 工具点击该截图内坐标 (392, 638)。
"$CAT" --ai-status
"$CAT" --ai-end
```

参数为 bundle ID、目标截图 x/y、截图宽/高、可选 left/right/both。对相似或不匹配的窗口返回错误，不猜测。标记不是点击结果，实际点击后需检查应用状态。若无法定位或应用不在前台屏幕，跳过标记，仍按正常 Computer Use 规则操作；不能假称有猫咪指示。当前没有全局 Computer Use 事件回调，各任务须主动调用视觉接口。

## 验收
- Apple Silicon Mac 已从源码构建并运行。
- 真实 Computer Use 点击计算器加号，独立浮层标记中心与截图坐标映射一致（误差 0 pt）；真实系统指针保持可见，8 秒后自动隐藏。
- 注意：这是实验性本地视觉辅助，不是 OpenAI 官方 Computer Use 插件，不会自动捕获所有 AI 操作，必须由使用工具的智能体主动标记。Windows 未实现此模式。

## 本地 Codex 自动触发（官方 Hooks）

macOS 实验版可接入 [Codex Hooks 官方机制](https://learn.chatgpt.com/docs/hooks)。工具开始时显示独立三花猫与「AI 正在操作」标签，在结束约 2.5 秒后隐藏。自动提示不冒充精确点击位置；准确坐标仍可用上面的主动标记接口。

1. 根据本项目构建并安装实验版猫猫光标，在菜单开启 AI 专属光标。保留正常鼠标。
2. 把 `hooks/catcursor_hook.py` 复制到 `~/.codex/hooks/catcursor_hook.py`；将 `hooks/hooks.example.json` 的两个事件组添加到 `~/.codex/hooks.json`，保留已有 hooks。不要覆盖其他 hooks 或修改信任状态。
3. 在本地 Codex 设置 → Hooks（或 CLI `/hooks`）审核并信任这两条指定命令。之后以本地 Work/Codex 任务验证实际 Computer Use 工具触发。
4. 若想取消，在 Hooks 设置禁用这两条钩子，或移除新增的事件组；也可以关闭猫猫菜单的 AI 专属模式。没有钩子信任绕过，钩子不改变工具参数、不批准操作，也不存储截图、提示词、点击内容或键盘数据。

### 支持范围与验证
- 仅本地编排、执行的 Codex/Work 任务。个人云端 Dot 不运行本地 hooks。Cloud 与企业托管的全局 MCP hooks 规则不同。
- 钩子只匹配 Computer Use MCP 名称。特殊工具路径可能不发出 hook，需在实际客户端核验。
- 已通过格式化 PreToolUse/PostToolUse 事件的本机模拟测试：标签和浮层可见、真实指针保留、无虚假点击红点，结束后隐藏。实际 Codex 触发仍待用户审核后验收。
