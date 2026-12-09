# recoow

iOS、Android、Web 与共享后端组成的个人记录应用。后端使用 PostgreSQL，通过统一 OpenAPI 契约提供同步和资源管理接口。

移动端通过 `/api/sync/capabilities` 的协议、实体契约版本及必需能力判断同步兼容性，不比较各平台的应用或本地数据库版本号。仅在配置了服务器并成功收到有效能力响应、确认不兼容后暂停同步；未配置或网络不可达不作版本不兼容判断。本机记录、待同步队列和检查点保留。因不兼容暂停后，应用启动、回到前台或进程存活时网络恢复会只读校验服务器能力；确认兼容后清除旧的不兼容提示，同步仍保持关闭，真实记录冲突继续保留。离线或无效响应不清除提示；手动重新开启同步也会再次校验。

同步需同时具备有效账号连接并开启同步。iOS 在本机记录操作保存后、启动或回到前台、网络恢复及手动同步时触发，运行中的重复请求合并，失败按退避重试；没有固定周期轮询。Android 的本机变更触发、联网约束和周期补偿见 [Android 同步说明](android/README.md#同步)。两端均通过下一轮同步拉取其他设备的变化，没有服务器实时推送；正常同步期间仍可记录与编辑。

iOS 将设备令牌保存在仅限本机的 Keychain 中，设备首次解锁后可用于自动同步。升级时成功写入 Keychain 后才删除旧版偏好设置中的令牌。服务端确认凭据失效后，客户端清除令牌并停止同步，重新登录原账号时继续使用本机资料和已有同步检查点。

## 项目文档

- [项目协作指南](AGENTS.md)
- [设计规范与移动端差异](DESGIN.MD)
- [后端配置与接口](backend/README.md)
- [部署、迁移与备份恢复](deploy/README.md)
- [Android 开发](android/README.md)
- [Web 开发](web/README.md)与[工作台设计规范](web/DESIGN.md)
- [版本管理](VERSIONING.md)

## 版本管理

Android、iOS、后端和 Web 独立升版，统一使用 `python3 scripts/version.py show/check/bump`。配置、构建编号及发布规则见 [VERSIONING.md](VERSIONING.md)。

`scripts/` 保存构建、契约生成和版本管理工具；回归测试统一位于 `tests/`。安装 `scripts/requirements.txt` 后，可运行 `python3 -m unittest discover -s tests -t .`；Docker 整实例测试按环境变量显式启用。

# 生成 iOS 模型资源

```sh
make decision-models-ios
```

# iOS 依赖拉取缓慢 / 卡住

工程通过 SwiftPM 引用远程包（`GRDB.swift`、`Lightbox` 等），网络不佳或本地缓存损坏时，`xcodebuild` 解析依赖会长时间卡住甚至失败。

`make generate-ios-api` 使用固定版本的 OpenAPI Generator 的 `swift6` 生成器，生成包采用 Swift 6 语言模式。`ios/build-tools/openapi-templates/Package.swift.mustache` 使 iOS 最低版本与应用保持一致，并使用当前工具链支持的平台版本；URLSession 与模型实现沿用上游模板。不要直接修改 `generated/ios-api`。切换生成器时应重新生成整个目录，避免旧基础设施文件混入新包。

应用复用生成模型，账号与同步请求由 `ios/recoow/Core/Sync/RecoowAPIClient.swift` 发送。升级生成器时应检查模型编码、解码及未知字段保留的兼容性；生成 SDK 的回调接口与应用网络客户端分别维护。

## 已有完整缓存时跳过远程更新

依赖已下载且本地版本引用完整时，GitHub 连接超时或出现 HTTP/2 错误，可以使用已有缓存解析依赖：

```sh
xcodebuild -resolvePackageDependencies \
  -disablePackageRepositoryCache -skipPackageUpdates \
  -project ios/recoow.xcodeproj -scheme recoow
```

`-skipPackageUpdates` 跳过已有依赖仓库的远程更新；缺失的依赖仍需下载，因此这不是离线安装参数，也不能修复损坏的缓存。若报 `no versions ... match the requirement`，先确认本地仓库是否缺少版本标签，再修复缓存。

解析成功后，可使用已解析的依赖构建模拟器版本：

```sh
xcodebuild -project ios/recoow.xcodeproj -scheme recoow \
  -destination 'generic/platform=iOS Simulator' \
  -skipPackageUpdates -disableAutomaticPackageResolution \
  CODE_SIGNING_ALLOWED=NO build
```

## 强制重新解析（跳过本地缓存）

```sh
xcodebuild -resolvePackageDependencies -disablePackageRepositoryCache \
  -project ios/recoow.xcodeproj -scheme recoow
```

- `-resolvePackageDependencies`：只解析依赖，把包 clone 到 DerivedData 的 `SourcePackages` 并写回 `Package.resolved`，不编译。
- `-disablePackageRepositoryCache`：跳过本地 git mirror 缓存（`~/Library/Caches/org.swift.swiftpm/repositories`），强制从远端重新 clone。

**适用场景**：报 `Revision ... does not match`、`Unable to resolve package`，或解析长时间无响应，怀疑缓存过期/损坏时。

**注意**：这不是加速参数。全量重新 clone 本身更慢，只在缓存出问题时使用；日常拉取不要加。

## 缓存还不干净就整个删掉

```sh
rm -rf ~/Library/Caches/org.swift.swiftpm
rm -rf ~/Library/Developer/Xcode/DerivedData/recoow-*
```

配合上面的命令重跑一次即可。

## 真正加速：走镜像或 SSH

`-disablePackageRepositoryCache` 解决的是「拉不动」，不是「拉得慢」。持续慢是 GitHub 连通性问题，换源更有效：

```sh
# 用镜像替换 GitHub 地址（一次配置，全局生效）
git config --global url."https://gitclone.com/github.com/".insteadOf "https://github.com/"

# 还原
git config --global --unset url."https://gitclone.com/github.com/".insteadOf
```

若 SwiftPM 未读到该改写（它内部用 libgit2，部分场景不生效），改用代理或把工程依赖地址换成 SSH：

```sh
git config --global url."git@github.com:".insteadOf "https://github.com/"
```

解析完成后可用上面的 `--unset` 回滚配置；不要把 `Package.resolved` 里的版本锁当缓存删掉，重新解析会重新挑版本。
