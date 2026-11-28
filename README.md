# IOS27StatusBar

<!-- build: 1 -->

仿 iOS 27 扁平线性状态栏 · Dopamine rootless · ElleKit · iOS 16.0+

| 项 | 值 |
|---|---|
| 包名 | `com.yourname.ios27statusbar` |
| 架构 | `iphoneos-arm64`（rootless） |
| 目标 | iPhone SE2 (arm64e) / iPhone arm64 |
| 系统 | iOS 16.0 起（实测 16.1.1） |
| 依赖 | `com.ellekit.ellekit` |
| 安装路径 | `/var/jb/Library/MobileSubstrate/DynamicLibraries/` |

## 目录

```
.
├── Makefile                      # rootless 编译配置
├── control                       # deb 控制文件
├── Tweak.xm                      # 核心：hook UIStatusBar_Modern / STUIStatusBar
├── RootListController.{h,m}      # 设置页控制器（含注销）
├── Resources/
│   ├── Info.plist                # 偏好 Bundle 描述
│   └── Root.plist                # 设置项布局
├── ci/make_repo.py               # 生成 Packages / Release / index.html
└── .github/workflows/build.yml    # CI：出 deb + 发布 gh-pages 源
```

## 实现映射（iOS 16 真实类名）

| 需求 | 实现 |
|---|---|
| 左侧时间 | `STUIStatusBarTimeView` 内 `UILabel` → `systemFontOfSize:*1.12 weight:.semibold` |
| 隐藏运营商 | `STUIStatusBarOperatorNameView` / 类名含 `Carrier` → `hidden = YES` |
| 线性信号/WiFi | 类名含 `Cellular`/`WiFi` 子树里的 `UIImageView` → SF Symbol `cellularbars` / `wifi`，`UIImageSymbolWeightMedium` |
| 电量百分比 | 类名含 `Battery` 的 `UILabel` 同步时间字号与字重 |
| 深浅色 | 全用 `UIColor.labelColor` + `AlwaysOriginal` 渲染，跟随 `traitCollection` |
| 设置生效 | 设置页「注销 SpringBoard」→ `/var/jb/usr/bin/sbreload`，失败回退 `killall -9 SpringBoard` |

## 本地编译

```bash
export THEOS=$HOME/theos
make package FINALPACKAGE=1
# 产物：packages/com.yourname.ios27statusbar_1.0.0_iphoneos-arm64.deb
```

安装：

```bash
make install            # 需要 THEOS_DEVICE_IP / SSH
# 或把 deb 拷进手机，Sileo / Filza 安装
```

## CI 自动编译

推到 `main` 即构建，产物在 Actions 的 `deb` artifact；打 `v*` tag 会同时发 Release 并更新 gh-pages 源。

## 搭 Sileo 软件源（GitHub Pages）

1. 新建仓库（如 `ios27-repo`），Settings → Pages → Source 选 `gh-pages` 分支。
2. 本地生成索引：

```bash
mkdir -p debs && cp packages/*.deb debs/
python3 ci/make_repo.py debs --origin https://<用户名>.github.io/ios27-repo --out public
```

3. 把 `public/` 推到 `gh-pages`：

```bash
cd public && git init -b gh-pages && git add -A \
  && git commit -m "repo" \
  && git remote add origin git@github.com:<用户名>/ios27-repo.git \
  && git push -f origin gh-pages
```

4. 手机 Sileo → 软件源 → 添加 `https://<用户名>.github.io/ios27-repo`。
   首页 `index.html` 里有 `sileo://source/...` 一键添加按钮。

生成的索引文件作用：

| 文件 | 作用 |
|---|---|
| `Packages` | 包的元数据清单，Sileo 拉这个 |
| `Packages.gz` | 同上 gzip 版，省流量 |
| `Release` | 源信息 + 架构声明，必须含 `iphoneos-arm64` |
| `index.html` | 网页落地页，带一键添加链接 |

## 调试

```bash
# 看插件是否加载
log stream --predicate 'process == "SpringBoard"' --level debug | grep IOS27

# 手动重载
/var/jb/usr/bin/sbreload

# 卸载
sileo remove com.yourname.ios27statusbar
```

## 已知边界

- 图标没有“iOS 27 官方素材”可引用，用 SF Symbols 的中等字重表达线性观感；要换成自定义 PNG 只需替换 `IOS27Symbol()` 的返回图。
- 状态栏层级属于私有实现，系统大版本升级（17/18）里类名可能变化；`IOS27Walk` 全部按类名子串匹配 + 深度保护，命中不到时是“无效果”而不是崩溃。
