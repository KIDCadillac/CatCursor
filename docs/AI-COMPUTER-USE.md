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
