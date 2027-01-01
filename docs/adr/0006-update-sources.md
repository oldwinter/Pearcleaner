# ADR-0006 同一路径的自更新应用优先显示 Sparkle 更新

## 背景

同一应用可能同时出现在 Homebrew 和 Sparkle 的结果中。`UpdateManager` 的注释说明，去重是为了尊重开发者选用的内置更新方式，并避免重复展示。

## 决策

关闭 `showAutoUpdatesInHomebrew` 时，Homebrew 检查会预先跳过 `auto_updates=true` 的 cask。开启时，`scanForUpdates` 汇总结果后，只在 Sparkle 也返回相同应用路径时移除这类 cask 的 Homebrew 条目。

## 状态

已采用

## 后果

开启该选项仍可能只看到 Sparkle 条目。若 Sparkle 没有返回同一路径，去重步骤会保留已有的 Homebrew 结果。不同路径的副本不会因同名而合并。

## 依据

- 源码见 [HomebrewUpdateChecker.swift](../../Pearcleaner/Logic/AppsUpdater/HomebrewUpdateChecker.swift#L15)、[UpdateManager.swift](../../Pearcleaner/Logic/AppsUpdater/UpdateManager.swift#L473)。
- 提交见 [`f9740fd`](https://github.com/oldwinter/Pearcleaner/commit/f9740fdae1d4450610e5852bf682ef59a13d8e9c) 按来源和自更新标记筛选，[`623e73e`](https://github.com/oldwinter/Pearcleaner/commit/623e73e808834115dc3c6ac507611a5b1ba632b2) 按应用路径去重。
