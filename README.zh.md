# DSH 对话截屏

[![DSH Market](https://raw.githubusercontent.com/2BingLing/dsh-market/master/assets/readme/badge-listed-zh.svg)](https://dsh.market/) [![仅 Windows](https://img.shields.io/badge/platform-Windows-0078d4)](#安装)

截屏入口有两个位置：输入框工具栏的相机按钮，以及输入框「+」菜单里的「截图」一行。点任意一处都能拖出选区（界面就是常见截图工具那套：选区外压暗、虚线选框、尺寸标签、底部工具条），确认后 PNG 作为图片附件插入当前草稿。也能直接用键：窗口里按 `Ctrl+Shift+X`，任何应用在前台时按全局热键 `Alt+Shift+S`。默认两处入口都放，可以在「设置 → 截图」里改成只放菜单或只放按钮。

![选区界面](https://raw.githubusercontent.com/mbcc5732/dsh-screenshot/main/docs/preview.png)

![涂画演示：框选 → 画圈 → 箭头 → 序号 → 文字 → 马赛克 → 插入对话](https://raw.githubusercontent.com/mbcc5732/dsh-screenshot/main/docs/flow.gif)

**仅 Windows**：遮罩层是 Windows PowerShell + WinForms 窗口，其他平台会被显式拒绝（HTTP 501），不会悄悄失败。

## 功能

- **区域截图**：桌面任意拖框；只点一下窗口则整窗截取。松手后仍可挪位、改大小。按下截图键的一刻 DSH 窗口自己收起（和常见截图工具一样），所以截出来的图里不会有它自己。
- **可撤销的涂画**：画笔、方框、箭头、序号、文字、马赛克、换色、逐笔撤销，画在生成图之上的透明层里；画笔粗细和马赛克强度各自右键切换 细/中/粗。
- **一键插入对话**：裁剪 + 合成标注后直接作为图片附件进当前草稿，不落盘；确认的一刻 DSH 窗口自动到前台，用全局热键在别的应用里截的图不用手动切回来才看得到。
- **两个入口可切换**：工具栏相机按钮 + 「+」菜单「截图」行（`dsh-screenshot:placement` 记忆选择）。
- **窗口内快捷键**：在 DSH 窗口里按 `Ctrl+Shift+X` 就能直接开始截图，可在「设置 → 截图」里换成 `Ctrl+Shift+A` / `Alt+Shift+S` 或关闭；同一时刻只允许一次截图，连按不会叠出两个遮罩。
- **系统级全局热键**：DSH 在后台、被别的应用盖住时也能按 `Alt+Shift+S` 直接截，截完的图自动落到当前打开的那个草稿里，不用先切回 DSH；可在「设置 → 截图」里换成 `Ctrl+Alt+Shift+X` 或关闭。
- **悬浮球**：桌面上常驻一颗 48px 的小圆球，点一下就开始截图（和全局热键同一套流程，不用切回 DSH）。按住可以拖到任意位置，位置会记住；右键可「隐藏悬浮球」或「退出截图服务」。截图开始的一刻它自己让开，不会出现在画面里。可在「设置 → 截图 → 悬浮窗」里关掉。
- **零配置**：不要密钥、不联网、不起额外服务；`Ctrl+Z` 撤销，`Esc` 取消。
- **仅 Windows**：PowerShell + WinForms 遮罩，其他平台显式返回 501。

## 用法

1. 点「+」菜单里的「截图」（或工具栏相机按钮，看你把入口放在哪）；也可以按快捷键：DSH 窗口里 `Ctrl+Shift+X`，任何应用在前台都能用的全局热键 `Alt+Shift+S`。
2. 拖框选区；只点一下某个窗口则选中该窗口，悬停时先用虚线框预览。
3. 松手后仍可编辑：框内按住拖动整体挪位，拖四角/四边白色圆手柄改大小。
4. 涂画：工具条左侧是 [画笔][方框][箭头][序号][文字][马赛克][撤销][颜色]，点一下启用，再点同一图标就回到「移动选区」。画笔随手拖出任意线；方框、箭头、马赛克拖出矩形范围；马赛克会采样选区内的原图打码；**序号**每点一下就落一个 1、2、3… 的圆标，做步骤图最省事；**文字**点一下就地出现输入框，打完字 `Enter` 落下、`Esc` 取消、点别处也会落下；颜色按钮循环切换 红/黄/蓝/黑/白；`Ctrl+Z` 或点撤销删掉最后一笔。**右键点画笔或马赛克按钮**可切 细/中/粗，悬停提示会显示当前档位。
5. `Enter`、框内双击、或工具条「✓ 插入对话」确认——确认时 DSH 窗口会被拉到前台，用全局热键在别的应用里截的图，回来就能看到附件；「复制」只进剪贴板不关闭（标签短暂显示「已复制」）；「取消」/`Esc` 放弃。
6. 图片出现在输入框，写问题后正常发送。

**画了第一笔后选区会锁住**：标注是画在屏幕坐标上的，这时候再挪框或改大小会让标注和最终裁剪错位，所以要先撤销干净再调选区。

### 入口位置

「设置 → 截图」里有四个区块：「截图入口」三个选项、「截屏快捷键」四个选项、「全局热键」三个选项、「悬浮窗」两个选项，选完立刻生效（存在浏览器 localStorage，重启 DSH 也记得）：

- **两处都放**（默认）：按钮 + 菜单行。
- **仅“+”菜单**：按钮收起来，只留菜单行（菜单行排在「添加」分组里、紧贴「文件」下面）。
- **仅工具栏按钮**：光有输入框左侧的相机按钮。

界面：选区外整屏压暗 50%，选区内保持原亮度；深色细虚线选框、8 个白色圆形手柄、左上外侧白底圆角尺寸标签、选区下方白色圆角工具条（左侧 8 个涂画图标 + 复制 / 取消 / ✓ 插入对话，同款扁平样式）。不弹任何提示气泡。

## 配置

唯一的设置是「入口放在哪」和两个键位，都在界面里改，没有配置文件：

| 键 | 取值 | 默认 |
| --- | --- | --- |
| `dsh-screenshot:shortcut` (localStorage) | `ctrl+shift+x` / `ctrl+shift+a` / `alt+shift+s` / `off` | `ctrl+shift+x` |
| `dsh-screenshot:hotkey` (localStorage) | `alt+shift+s` / `ctrl+alt+shift+x` / `off` | `alt+shift+s` |
| `dsh-screenshot:placement`（localStorage） | `both` / `menu` / `toolbar` | `both` |

全局热键由常驻的遮罩进程向 Windows 注册（`RegisterHotKey`），悬浮球也是它创建的窗口，所以两者都只在 DSH 运行期间存在：DSH 退出，热键与悬浮球一起消失，不会留下后台残留。

在「+」菜单的「截图入口」里选，重启 DSH 后仍然记得。除插件本身外无需安装任何东西。

## 安装

```bash
dsh plugin --profile web add github:mbcc5732/dsh-screenshot
```

- **本地**：把本目录放进 `default-workspace/`，用 `cordis.patch.yml` 挂载即可（当前就是这种用法）。
- **走插件市场索引**：把 `https://mbcc5732.github.io/dsh-screenshot/index.json` 添加为索引源，搜「截图」即可安装，与上一条是同一个包，细节见下一节。

## 上架到插件市场

DSH 的插件市场是一份 **索引 JSON**（format 1），不是应用商店后台上传：把索引放到任意 HTTPS 可达地址，用户在插件市场里添加该地址作为「索引源」，就能搜到并安装本插件。

1. 推到公开仓库（GitHub 等），确保仓库里包含本目录全部文件。
2. 生成索引：
   ```
   node market/build-index.mjs --repo https://github.com/<you>/dsh-screenshot
   ```
   有 git 检出时 `commit`、`publishTimestamp`、`origin` 都会自动读取；也可显式传 `--commit` / `--timestamp` / `--path`（子目录）。
   npm 源用 `--npm --registry https://registry.npmjs.org`（需要先把包真的发到 npm，且把 `name` 改成你自己的 scope）。
3. `market/index.json`（或 `docs/index.json`）传到任意 HTTPS 静态地址（GitHub Pages、对象存储、自己域名都行）。本仓库的索引已经托管好：

   ```
   https://mbcc5732.github.io/dsh-screenshot/index.json
   ```

4. 在 DSH 插件市场里添加这个 URL 作为索引源，条目即可安装，安装 spec 形如
   `git+https://github.com/mbcc5732/dsh-screenshot.git#<40位commit>`。

重新发布（改了代码之后）：提交推送，然后用当前 HEAD 重新生成 `docs/index.json` 再推一次。

```
git add . && git commit -m "..." && git push
node market/build-index.mjs --out docs/index.json
git add docs/index.json && git commit -m "index: rebuild" && git push
```

`market/example.index.json` 是用示例仓库生成的样例，结构可通过 DSH 自带校验器（`@deepseek-ai/dsh-plugin-market-index` 的 `parseMarketIndex`）。

进官方索引需要 DeepSeek 团队收录，本仓库没有自助入口。

## 权限与实现说明

- 启动一个常驻 `powershell.exe`（`capture.ps1 -Serve`）做预热，点击延迟约 130–220ms；进程随宿主退出，宿主异常消失时遮罩 1 秒内自关。
- 全屏抓取当前桌面（per-monitor DPI v2，缩放屏按物理像素），选区裁剪后写 PNG 到 `%TEMP%\dsh-screenshot-tool`，字节读回后立即删除；剪贴板另留一份。
- 上传的是你自己圈定的那块像素，不会有其它窗口内容进入附件。

## 文档

- `docs/DETAIL.zh.md` / `docs/DETAIL.md`：逐项行为与限制说明。
