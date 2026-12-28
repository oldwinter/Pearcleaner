# ADR-0002 按应用路径保存手动关联，允许文件暂时缺失

## 背景

用户可以把扫描出的孤立文件关联到某个应用。`c31ec12` 的注释说明，文件消失后保留关联，可以在文件重新出现时恢复它。

## 决策

`ZombieFileStorage` 在 `UserDefaults` 中保存应用路径到文件路径列表的映射。图形界面的应用扫描只合并仍存在的关联文件。恢复关联时，按当前应用列表清理失效的应用路径。选用应用路径作为键的原因未知（rationale unknown）。

## 状态

已采用

## 后果

关联保留期间，文件在原路径重建后会再次出现。应用换路径后不会继承旧关联。CLI 的 `finalizeCollectionCLI` 没有这一步合并。

## 依据

- 源码见 [ZombieView.swift](../../Pearcleaner/Views/ZombieView/ZombieView.swift#L607)、[AppState.swift](../../Pearcleaner/Logic/AppState.swift#L571)、[AppPathsFetch.swift](../../Pearcleaner/Logic/AppPathsFetch.swift#L472)。
- 提交见 [`5d207c1`](https://github.com/oldwinter/Pearcleaner/commit/5d207c1fdbd4a850b33e62dc48b2efc0d67a40e3) 引入手动关联，[`94ff6c1`](https://github.com/oldwinter/Pearcleaner/commit/94ff6c166180abd4c491f9447bbc6b5dd35d85d5) 清理失效应用路径，[`c31ec12`](https://github.com/oldwinter/Pearcleaner/commit/c31ec1218c889af417949aa3d57f40c469de65f5) 保留暂时缺失的文件关联。
