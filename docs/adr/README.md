# Pearcleaner 架构决策记录

这些记录从 [`7724df7`](https://github.com/oldwinter/Pearcleaner/commit/7724df7111bff82ae243301cf701992ef05ecf19) 的代码和提交历史逆向整理。“已采用”表示该版本已实现这项决策，不代表曾有正式评审。

- [ADR-0001 应用扫描和孤立文件扫描共用例外规则](0001-file-ownership.md)
- [ADR-0002 按应用路径保存手动关联，允许文件暂时缺失](0002-orphan-associations.md)
- [ADR-0003 集中校验删除路径，按批次移入废纸篓并记录还原位置](0003-trash-undo.md)
- [ADR-0004 特权命令优先走 XPC 助手，失败时回退到系统授权](0004-privileged-commands.md)
- [ADR-0005 Finder 和 Sentinel 通过深层链接把应用路径交给主应用](0005-external-app-paths.md)
- [ADR-0006 同一路径的自更新应用优先显示 Sparkle 更新](0006-update-sources.md)
- [ADR-0007 安装时复用检查阶段选定的 Sparkle 更新条目](0007-sparkle-selection.md)
