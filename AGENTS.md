# Fila

本仓库是 `mlgm66/Fila`，上游为 `owngoal-dev/Fila`。产品只面向 iOS 15+，`Packages/FilaKit` 可在 macOS 上测试。同步上游时核对以下分叉行为。

## 验证

- `CI=1 make check` 检查工程、打包、本地化、无障碍及架构规则，保留现有字符串目录。检查项以 Makefile 和 Scripts 为准。
- `make harness` 运行 SwiftPM 测试和音乐导入检查。跨卷测试需将 `FILA_CROSS_VOLUME_TEST_ROOT` 和 `FILA_JOB_TEST_VOLUME` 指向另一卷上的专用测试目录。
- `CI=1 make compile` 和 `CI=1 make compile-sandboxed` 分别编译完整版和沙盒版。`CI=1 make packages` 构建并校验两种 DEB、TIPA 和 IPA，保留构建号。
- 模拟器验证界面和本地后端。特权后端、权限和安装布局需在对应环境实测。仅在用户授权的设备上安装，破坏性测试使用隔离样本。

## 文件操作

- `filad` 以 root 打开文件，通过 XPC 传递描述符。应用读取内容，守护进程不传输文件字节。无特权时使用 `LocalFileService`。特权压缩和解压交给 `fila-archive`。
- 文件操作使用 `FilaFileOps`，禁止借助 shell 或增加通用 XPC 执行接口。日志不得包含文件内容、凭据或命令参数。
- 先规范化路径并通过 `FilaGuard`，再固定父目录，按描述符操作。破坏性操作不跟随符号链接，清理和递归属性修改不得殃及其他硬链接。
- 保存时在目标同目录暂存，保留原有元数据，原子替换。批量复制保留 ACL、扩展属性和稀疏文件的空洞。临时工作区仅清理本应用创建并校验过的条目。
- 发布前复核源、目标目录和已有目标的身份与版本。跨卷移动先完成目标写入，再复核源后移除。目录替换进入提交阶段后报告实际结果，部分失败要保留并报告恢复路径。
- 默认删除到 `.fila-trash`，还原时不得覆盖已占用的原路径。文件标签随扩展属性移动，`FileTagStore` 同步目标和备份路径的索引。
- 任务按连接代次和任务号匹配，断线后不自动重放写操作。复制可重复粘贴，移动成功只消费发起时的剪贴板版本，取消或失败保留选择。
- 改动文件操作时复核竞态、失败和取消后的数据状态。音乐库删除曾出现后续查询异常，只用可恢复的测试库验证删除后查询。

## 界面与交互

- 沿用 UIKit、SnapKit、Then 和现有弹窗与 Toast 封装。新增文案同步英语及 12 种译文。
- `TabNavigationController` 复用 `TabActionBar` 的搜索、最近、收藏、设置和标签页按钮。iOS 26+ 各自使用独立玻璃背景。保留标题长按路径、选择工具栏及查看器隐藏底栏的行为。
- 保留标签概览的可逆缩放、减少动态效果、拖动排序和关闭交互。检查快速连点和 iPad 侧栏展开时的卡片边界。页面实际显示后才记入最近访问。
- 粘贴冲突回归用 `bash Tests/test-keyboard-paste.sh /path/to/Fila.app 27.2`，传入模拟器构建，验证一次 ⌘V 即弹窗，取消后文件不变。

## 构建与发布

- 主应用和 DEB 标识为 `com.mlgm.fila`。保留 `wiki.qaq.filad`、`wiki.qaq.fila.service` 和现有权限标识，勿批量替换上游命名。RootHide 和 rootless 共用原生二进制，安装路径由 `InstallRoot` 解析。
- 版本以 `Configuration/Version.xcconfig` 为准。对外只显示发布版本，内部继续校验模块版本和构建号。打包时检查编辑器补充译文，尤其是增量构建。
- `Packages/SMBClient` 含本地分页和响应校验修改。更新时核对 `Licenses/smbclient/notice.json` 中的来源与版本，并保留许可证和本地修改。
