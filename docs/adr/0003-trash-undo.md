# ADR-0003 集中校验删除路径，按批次移入废纸篓并记录还原位置

## 背景

早期多个功能各自执行删除。`2a43417` 明确提出让这些操作可以撤销，并把路径校验集中到一处。

## 决策

图形界面和 CLI 的移入废纸篓操作共用 `FileManagerUndo.deleteFiles`。它过滤受保护的目录，将同批文件移到废纸篓内的时间戳目录，并记录原路径与目标路径。即时撤销和持久历史都调用 `restoreFiles`。

## 状态

已采用

## 后果

保护规则精确匹配目录本身，子项仍可单独处理。历史只保存路径映射等元数据。清空废纸篓后，即使记录还在，恢复操作也会跳过已消失的批次。

## 依据

- 源码见 [Logic.swift](../../Pearcleaner/Logic/Logic.swift#L474)、[UndoManager.swift](../../Pearcleaner/Logic/UndoManager.swift#L62)、[UndoHistoryManager.swift](../../Pearcleaner/Logic/UndoHistoryManager.swift#L109)。
- 提交见 [`2a43417`](https://github.com/oldwinter/Pearcleaner/commit/2a43417b50746376fcb1ebd091b69e08480ec796) 集中校验与移入废纸篓，[`6e9c7c7`](https://github.com/oldwinter/Pearcleaner/commit/6e9c7c7c43ccdd9175d15925d77b476caa32dd92) 增加持久撤销历史。
