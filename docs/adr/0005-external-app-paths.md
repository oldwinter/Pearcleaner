# ADR-0005 Finder 和 Sentinel 通过深层链接把应用路径交给主应用

## 背景

Finder 扩展接收用户选中的应用，Sentinel 监听用户废纸篓中的应用。选用 `pear://` 传递路径的原因未知（rationale unknown）。

## 决策

两个进程都把路径写入链接的 `path` 参数。Finder 使用主机名 `com.alienator88.Pearcleaner`，Sentinel 使用 `openApp`。二者均未列入 `DeepLinkActions.allActions`，因此主应用将它们和拖入的应用放进同一个处理队列。

## 状态

已采用

## 后果

主应用检查路径是否存在，并对待处理路径去重。两个入口都依赖未注册主机名的默认分支，改动该分支会同时影响它们。

## 依据

- 源码见 [FinderOpen.swift](../../FinderOpen/FinderOpen.swift#L59)、[main.swift](../../PearcleanerSentinel/main.swift#L58)、[MainWindow.swift](../../Pearcleaner/Views/MainWindow.swift#L142)、[DeepLink.swift](../../Pearcleaner/Logic/DeepLink.swift#L75)。
- 提交见 [`bf7771c`](https://github.com/oldwinter/Pearcleaner/commit/bf7771cf616dd2a9192738553b1fd3b699f0cb8f) Finder 发送路径，[`676fbed`](https://github.com/oldwinter/Pearcleaner/commit/676fbed3c836c71a1cd824f99c20a7ff9250c1bd) 调整 Sentinel 链接与主应用分流。
