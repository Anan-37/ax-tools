# ax

macOS 辅助功能小工具：**读、找、点**任意 App 的界面元素。一个二进制，无依赖（Swift 编译，系统框架即可）。

适合让 agent / 脚本「看懂」App 界面并操作它——尤其是抖音、ChatGPT 这类 WebView 界面（AppleScript 读不进去），浏览器里的网页元素也能读（`./ax Safari`）。

## 用法

```bash
./ax <App>              # 读当前窗口的文本（每行文本，菜单除外），浏览器则读当前网页
./ax <App> --refs       # 读 JSON：每项带 ref、role、文本、坐标
./ax find <App> <名字>  # 按名字/角色找元素，输出 ref
./ax click <App> <ref|名字> [--verify] [--no-restore]
./ax click-at <App> <x> <y> [--verify] [--double] [--right]
./ax pos                          # 打印光标坐标
./ax move <x> <y>                 # 移动光标
./ax drag <x1> <y1> <x2> <y2>     # 从 A 拖到 B
./ax scroll <dy> [--at <x> <y>]   # 滚轮，负数向下；可选先移动光标
./ax shot [<path>]                # 截全屏（默认 /tmp/ax-shot.png）
```

- `App` 用显示名，如 `抖音`、`ChatGPT`
- `click` 物理点击元素中心（CGEvent），点完默认把光标挪回原处
- `--verify` 点完自动重读界面，输出 `changed` / `added` / `removed`，确认页面真变了
- `--no-restore` 不恢复光标
- 需要系统「辅助功能」权限：系统设置 → 隐私与安全性 → 辅助功能（终端/运行它的 App）

## 已知情况

- 只输出一行 `AXApplication :: <名字>`、没有窗口内容时，多半是那个窗口被最小化了，AX 不暴露最小化窗口；先点开窗口再读。

## 编译

```bash
swiftc -O ax.swift -o ax
```

没有 Xcode 也能编译（只装命令行工具即可）。

## 示例

```bash
./ax 抖音                                  # 看当前页面文本
./ax find 抖音 推荐                        # 找到「推荐」链接的 ref
./ax click 抖音 推荐 --verify              # 点击并确认页面切换
./ax click-at 抖音 301 210 --verify        # 按坐标点击
```

## 许可

个人自用。
