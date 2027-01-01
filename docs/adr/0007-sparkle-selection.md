# ADR-0007 安装时复用检查阶段选定的 Sparkle 更新条目

## 背景

部分应用的版本检查曾出错。`cb55c07` 引入了自定义版本选择逻辑。`SparkleUpdateDriver` 的注释明确要求两个阶段选中同一版本。

## 决策

检查器把选定的 `SUAppcastItem` 存入 `UpdateableApp`。安装操作将该条目传给驱动，驱动在 `bestValidUpdate` 中优先返回它。

## 状态

已采用

## 后果

只要缓存条目仍在，安装阶段就沿用检查时的选择。没有缓存条目时，驱动返回 `nil`，交回 Sparkle 默认逻辑。

## 依据

- 源码见 [SparkleUpdateChecker.swift](../../Pearcleaner/Logic/AppsUpdater/SparkleUpdateChecker.swift#L275)、[Models.swift](../../Pearcleaner/Logic/AppsUpdater/Models.swift#L86)、[SparkleUpdateOperation.swift](../../Pearcleaner/Logic/AppsUpdater/SparkleUpdateOperation.swift#L51)、[SparkleUpdateDriver.swift](../../Pearcleaner/Logic/AppsUpdater/SparkleUpdateDriver.swift#L293)。
- 提交见 [`cb55c07`](https://github.com/oldwinter/Pearcleaner/commit/cb55c072f9c4ce12b5a8e31b7044d7062b44c806) 自定义版本选择，[`7ae89ff`](https://github.com/oldwinter/Pearcleaner/commit/7ae89ffe9e09c4595bd437dd7fa7e17c0ecfccb4) 跨阶段传递选定条目。
