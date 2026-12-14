/// Shared Chinese strings: navigation rail, Settings screen, About and the
/// controls reused across screens. Screen-group translations live in the
/// sibling `zh_*.dart` files.
const Map<String, String> zhCommon = <String, String>{
  // Navigation rail and window-level titles.
  'Home': '首页',
  'Keychain': '密钥管理',
  'Tunnels': '隧道与跳板',
  'Snippets': '命令片段',
  'Known Hosts': '已知主机',
  'Logs': '日志',
  'Settings': '设置',

  // Settings tabs and language picker.
  'Terminal': '终端',
  'SFTP': 'SFTP',
  'Shortcuts': '快捷键',
  'About': '关于',
  'Language': '语言',
  'Interface language': '界面语言',

  // Terminal tab.
  'Terminal settings': '终端设置',
  'Cursor style': '光标样式',
  'Block': '方块',
  'Bar': '竖线',
  'Underline': '下划线',
  'Line spacing': '行间距',
  'Compact': '紧凑',
  'Normal': '正常',
  'Relaxed': '宽松',
  'Inset terminal text': '终端文字内边距',
  'Keep a small margin around the character grid': '在字符网格周围留出少量空白',
  'Use a bold face for terminal text': '终端文字使用粗体',
  'Font': '字体',
  'Default': '默认',
  'Text Size': '文字大小',
  'Terminal theme': '终端主题',
  'Theme': '主题',
  'Dark': '深色',
  'Light': '浅色',
  'Interface': '界面',
  'Import font (TTF/OTF)': '导入字体 (TTF/OTF)',
  "Imported fonts are stored in this device's app data.": '导入的字体保存在本机应用数据中。',

  // SFTP tab.
  'SFTP settings': 'SFTP 设置',
  'Follow the terminal directory': '跟随终端目录',
  "Open the file browser at the shell's current folder when supported":
      '支持时在终端当前目录打开文件浏览器',
  'Download folder': '下载文件夹',
  'Ask for a folder each time': '每次询问文件夹',
  'Clear download folder': '清除下载文件夹',
  'Downloaded files are written to this folder; the picker appears when no folder is set.':
      '下载文件将保存到此文件夹；未设置时会显示文件夹选择器。',

  // Logs tab.
  'Session logs': '会话日志',
  'Save session logs': '保存会话日志',
  'Record new terminal sessions as text transcripts. Existing sessions are not recorded retroactively.':
      '将新终端会话记录为文字日志，已有会话不会追溯记录。',
  'Transcripts are stored in the app data folder and appear in Logs, where they can be opened or deleted. Nothing is uploaded.':
      '会话记录保存在本机应用数据文件夹，可在日志中查看或删除；不会上传。',
  'Profile data': '配置数据',
  'Export sessions (JSON)': '导出会话 (JSON)',
  'Import sessions (JSON)': '导入会话 (JSON)',
  'Exports carry every saved host; secrets are written in the portable encrypted form. Importing never overwrites existing sessions — new ones are appended.':
      '导出包含全部已保存主机，密钥使用可移植加密形式写入；导入不会覆盖已有会话，只追加新会话。',

  // Shortcuts tab.
  'Keyboard shortcuts': '键盘快捷键',
  'Search the terminal buffer': '搜索终端缓冲区',
  'Clear the screen (sent to the shell)': '清屏（发送到 shell）',
  'Interrupt the running command': '中断正在运行的命令',
  'Backtab': '反向切换',
  'Move through the terminal buffer': '浏览终端缓冲区',
  'Run the command': '运行命令',

  // Shared controls.
  'Choose…': '选择…',
  'Remove host': '删除主机',
  'Cancel': '取消',
  'Delete': '删除',
  'Save': '保存',
  'Retry': '重试',
  'Close': '关闭',
  'Copy': '复制',
  'Copied': '已复制',

  // About tab.
  'A lightweight SSH / SFTP / Telnet / serial terminal with a Rust core and a Flutter desktop UI.':
      '轻量级 SSH / SFTP / Telnet / 串口终端，Rust 核心 + Flutter 桌面界面。',
  'Features': '功能特性',
  'Developer & credits': '开发者与鸣谢',
  'Maintained by 小白 and the XenTerm contributors.': '由 小白 与 XenTerm 贡献者共同维护。',
  'Thanks to xue-ding-e and noerror6 for their contributions, and to the open-source projects this app is built on: Flutter, shadcn_flutter, Rust, russh, rio-vt, Lucide, Simple Icons and Twemoji.': '感谢 xue-ding-e 与 noerror6 的贡献，以及本项目所依赖的开源项目：Flutter、shadcn_flutter、Rust、russh、rio-vt、Lucide、Simple Icons 与 Twemoji。',
  'Telnet / Serial': 'Telnet / 串口',
  'File browsing and transfers': '文件浏览与传输',
  'Network devices and serial consoles': '网络设备与串口控制台',
  'Tunnels and jump hosts': '隧道与多级跳板',
  'Automation without a JVM': '无需 JVM 的自动化接口',
  'Links': '相关链接',
  'Source code': '源代码',
  'Issue tracker': '问题反馈',
  'Releases': '版本发布',
  'License': '许可证',
  'Tap a link to copy it to the clipboard.': '点击链接即可复制到剪贴板。',
  'Exported 1 session to {file}': '已导出 1 个会话到 {file}',
  'Exported {count} sessions to {file}': '已导出 {count} 个会话到 {file}',
  'Imported 1 session ({skipped} already present, skipped)':
      '已导入 1 个会话（{skipped} 个已存在，已跳过）',
  'Imported {count} sessions ({skipped} already present, skipped)':
      '已导入 {count} 个会话（{skipped} 个已存在，已跳过）',

  // Mouse forwarding and download behaviour.
  'Forward mouse events to terminal applications': '将鼠标事件转发给终端应用',
  'Send clicks, drags and wheel scrolls to applications that ask for mouse reporting (htop, mc, …). Off keeps every pointer event in the desktop UI.':
      '把点击、拖拽与滚轮事件发送给请求鼠标上报的应用（htop、mc 等）；关闭后所有指针事件只由桌面界面处理。',
  'Always ask where to save downloads': '下载时总是询问保存位置',
  'Ignore the configured folder and open the picker for every download.':
      '忽略已配置的目录，每次下载都打开目录选择器。',
  'Downloaded files are written to this folder; the picker appears when no folder is set or "Always ask" is on.':
      '下载文件写入该目录；未设置目录或开启“总是询问”时会打开选择器。',

  // MCP & permissions.
  'MCP server': 'MCP 服务',
  'Enable MCP server': '启用 MCP 服务',
  'Allow the stdio/HTTP MCP service (xenterm mcp serve) to use this profile. Off by default.':
      '允许 stdio/HTTP MCP 服务（xenterm mcp serve）使用此配置，默认关闭。',
  'Access mode': '访问模式',
  'Restricted': '受限',
  'Full access': '完全访问',
  'Full access grants every permission below. The desktop app does not start an MCP server; these settings apply to the service started with "xenterm mcp serve".':
      '完全访问会授予下方所有权限。桌面应用本身不启动 MCP 服务；这些设置只作用于以“xenterm mcp serve”启动的服务。',
  'Permissions': '权限',
  'Use saved credentials': '使用已保存的凭据',
  'Let MCP tools use passwords and keys already stored by XenTerm. Secrets are never returned to clients.':
      '允许 MCP 工具使用 XenTerm 已保存的密码与密钥；凭据不会返回给客户端。',
  'Run commands on saved sessions': '在已保存会话上执行命令',
  'Allow non-interactive commands on saved SSH sessions under each session account.':
      '允许在已保存 SSH 会话的账号下执行非交互式命令。',
  'Transfer files': '传输文件',
  'Allow uploading local files and downloading remote files through MCP.':
      '允许通过 MCP 上传本地文件、下载远端文件。',
  'Every permission is independent and off by default; enabling one never grants another. Use the CLI permission mode for unattended automation.':
      '每项权限相互独立且默认关闭；启用一项不会连带授予其他权限。无人值守自动化请使用 CLI 的权限模式。',
  'Execution history': '执行历史',
  'Record command and file operations': '记录命令与文件操作',
  'Personal history of CLI/MCP operations. Off by default; enabling history never grants access, and command output is not stored.':
      'CLI/MCP 操作的个人历史，默认关闭；启用历史不会授予任何访问权限，也不会保存命令输出。',
  'Retention (days)': '保留天数',

  // ZMODEM upload prompt.
  'The remote asked to upload files through rz. Choose the local files to send.':
      '远端请求通过 rz 上传文件。请选择要发送的本地文件。',
  'Choose files…': '选择文件…',
  'Send': '发送',

  // WebDAV sync settings.
  'Sync': '同步',
  'WebDAV sync': 'WebDAV 同步',
  'Enable WebDAV sync': '启用 WebDAV 同步',
  'Allow this profile to upload its saved sessions to a WebDAV server and import the copy stored there.':
      '允许此配置把已保存的会话上传到 WebDAV 服务器，并从服务器导入副本。',
  'Server URL': '服务器地址',
  'https://dav.example.com/remote.php/dav/files/me':
      'https://dav.example.com/remote.php/dav/files/me',
  'WebDAV user name': 'WebDAV 用户名',
  'Remote file': '远端文件',
  'Accept invalid certificates': '接受无效证书',
  'Skip TLS verification for this server. Only use it with a self-signed certificate you control.':
      '跳过此服务器的 TLS 验证。仅用于你自己控制的自签名证书。',
  'Password is saved — leave blank to keep it': '密码已保存——留空则保留',
  'Password (stored encrypted by the core)': '密码（由核心加密保存）',
  'A password is already saved for this profile. Leave the field blank to keep it, or type a new password to replace it. The saved password is never shown here.':
      '此配置已保存密码。留空则保留，或输入新密码替换；已保存的密码不会显示。',
  'Leave the password field blank to sync without one. A password you type is stored encrypted by the core and is never shown again.':
      '密码留空则匿名同步；输入的密码由核心加密保存，之后不再显示。',
  'Upload to server': '上传到服务器',
  'Download from server': '从服务器下载',
  'Upload writes every saved session to the remote file as JSON. Download imports the remote copy; existing sessions are kept and only new ones are added. A download applies immediately, so reopen or refresh the session list to see the imported hosts.': '上传会把所有已保存会话以 JSON 写入远端文件；下载会导入远端副本，已有会话保留、只添加新会话。下载立即生效，请重新打开或刷新会话列表查看导入的主机。',
  'The sync could not be completed': '同步未能完成',
  'Upload finished.': '上传完成。',
  'Reopen or refresh the session list to see the imported sessions.':
      '重新打开或刷新会话列表以查看导入的会话。',
  // Update check.
  'Updates': '更新',
  'Check for updates automatically': '自动检查更新',
  'Look for newer releases on GitHub when the app starts. Manual checks always work, even when this is off.':
      '启动时在 GitHub 查找新版本。关闭后仍可手动检查。',
  'Check now': '立即检查',
  'The update check could not be completed': '更新检查未能完成',
  'The check reads release metadata from GitHub. When a newer build exists its release page is shown here; XenTerm does not download or install updates itself.':
      '检查会读取 GitHub 的发布信息；发现新版本时在此显示发布页地址，XenTerm 不会自行下载或安装更新。',
  'Current version: {current}': '当前版本：{current}',
  'Current version: {current} · latest: {latest}':
      '当前版本：{current} · 最新版本：{latest}',
  // Command bar.
  'Show the command bar': '显示命令栏',
  'Display the quick-command input row under the terminal. Turn this off to hide it.':
      '在终端下方显示快速命令输入栏；关闭后隐藏。',
  'Clear history': '清空历史',
  // Startup update banner.
  'A newer XenTerm build is available': 'XenTerm 有新版本可用',
  'Dismiss': '忽略',

  // Desktop context menus and responsive chrome.
  'Open': '打开',
  'Download': '下载',
  'Upload': '上传',
  'Copy path': '复制路径',
  'Copy address': '复制地址',
  'Copy host': '复制主机',
  'Copy command': '复制命令',
  'Copy endpoint': '复制端点',
  'Copy fingerprint': '复制指纹',
  'Copy visible screen': '复制当前屏幕',
  'More actions': '更多操作',
  'Back to session logs': '返回会话日志',
  'Close others': '关闭其他',
  'Close all': '全部关闭',
  'Toggle SFTP': '切换 SFTP',
  'New host in group': '在分组中新建主机',
  'Show transfers': '显示传输',
  'Hide transfers': '隐藏传输',
  'Terminal tools': '终端工具',
  'Switch to card layout': '切换为卡片布局',
  'Switch to row layout': '切换为列表布局',
  'Paste': '粘贴',

  'Accept': '接受',
  'Remote wants to send {name} ({size}) via sz': '远端请求通过 sz 发送文件 {name}（{size}）',
  'Command sent, but the history could not be saved': '命令已发送，但历史记录保存失败',
  'Copy file name': '复制文件名',

  // One-click update (download + install).
  'Download and install': '下载并安装',
  'Downloading the update…': '正在下载更新…',
  'Retry download': '重新下载',
  'The update package is downloaded and SHA-256 verified.':
      '更新包已下载并通过 SHA-256 校验。',
  'Install and restart': '安装并重启',
  'The update could not be installed': '更新安装失败',
  'The update has been installed.': '更新已安装。',
  'The update has been installed. Restart XenTerm to finish.':
      '更新已安装，请重启 XenTerm 完成更新。',

  '{feature} is available in the desktop app.': '{feature} 仅在桌面版中可用。',
};
