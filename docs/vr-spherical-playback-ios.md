# 应用内 VR 球面播放（iOS）

> 目标：在 iOS 客户端里直接播 180/360 球面片源，手指拖拽 + 陀螺仪转视角。
> 后端不动，Android/桌面端行为不变。

## 1. 与参考实现（家庭电影院 3.0 / Android）的对照

参考 App 的做法从 APK 反查得到：`androidx.media3.exoplayer.video.spherical.SphericalGLSurfaceView`
+ `CameraMotionListener`，外面包一层自研 `VrSphericalPlayerView`。也就是
「平台播放器解码 → 纹理 → 球面网格重投影 → 相机跟姿态」。

iOS 没有 Media3，因此用等价链路实现：

| 环节 | Android 参考实现 | iOS 本实现 |
| --- | --- | --- |
| 解码 | ExoPlayer（Media3） | AVPlayer / AVPlayerItemVideoOutput（BGRA） |
| 纹理 | `SURFACE_TYPE_SPHERICAL_GL_SURFACE_VIEW` | `CVMetalTextureCache` → `MTLTexture` |
| 重投影 | Media3 SceneRenderer | 自写 Metal 管线（`VRSphericalPlayer.swift`） |
| 姿态 | `CameraMotionListener`（陀螺仪） | `CMDeviceMotion`（`.xArbitraryZVertical`） |
| 模式枚举 | `播放模式` = 普通 2D / 360·180 × 全景·左右·上下 | 与之一致（`VrPlaybackMode`） |
| 控制方式 | `控制方式` = 手指拖动 / 跟随陀螺仪 / 两者同时 | 与之一致（`VrPlaybackControlMode`） |
| 回正 | `重置` | 顶栏「重置视角」+ 双击画面 |

文案沿用参考 App 的措辞（`360 全景 / 360 左右 / 360 上下`、`180 …`、`手指拖动画面`、
`跟随陀螺仪`、`手指和陀螺仪同时启用`），便于两边一致。

## 2. 代码落点

Dart（`lib/features/player/vr/`）：

| 文件 | 职责 |
| --- | --- |
| `vr_playback_mode.dart` | 播放模式 / 控制方式 / 显示方式枚举、文案、平台能力判定 |
| `vr_player_preference_provider.dart` | 上次选用的模式、控制方式、显示方式、视野（SharedPreferences） |
| `vr_spherical_controller.dart` | 与原生 PlatformView 的方法通道 + 事件通道封装 |
| `vr_spherical_view.dart` | `UiKitView` 宿主，模式变更透传给原生 |
| `vr_player_page.dart` | 全屏 VR 页：浮层控件、自动隐藏、进度回传 |
| `vr_playback_sheet.dart` | 「播放模式 / 控制方式 / 显示方式」弹层 |
| `movie_player_vr_button.dart` | 播放器顶栏的 `VR` 入口 |

接入点：`movie_player_surface.dart` 的顶栏 trailing 控件（仅 iOS 出现）+
`_openVrPlayer()`。进 VR 前暂停 media_kit（避免两路音频），退出后 seek 回原位置并续播。

iOS（`ios/Runner/`）：

| 文件 | 职责 |
| --- | --- |
| `VRSphericalPlayer.swift` | 插件注册、PlatformView、AVPlayer、Metal 渲染、相机、手势、陀螺仪、事件上报 |
| `AppDelegate.swift` | 注册 `VRSphericalPlugin` |
| `Info.plist` | `NSMotionUsageDescription` |
| `Runner.xcodeproj/project.pbxproj` | 把 `VRSphericalPlayer.swift` 加入 Runner target |

通道约定：

- PlatformView：`sakuramedia/vr_spherical_view`
- 方法通道：`sakuramedia/vr_player/<viewId>`，方法 `play / pause / seek / setMode /
  setControlMode / setStereoDisplay / setFov / resetView / dispose`
- 事件通道：`sakuramedia/vr_player/<viewId>/events`，事件 `state / error / tap`

## 3. 可调参数

集中在 `VRSphericalPlayer.swift` 顶部的 `VRSphericalConfig`：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `defaultHorizontalFov` | 90° | 默认水平视野，360 片源接近参考 App 观感 |
| `min/maxHorizontalFov` | 45° / 110° | 捏合缩放范围 |
| `touchSensitivity` | 0.85 | 拖过一屏宽 ≈ 转过 0.85 倍水平视野 |
| `cameraSmoothing` | 0.28 | 每帧向目标姿态收敛比例，越大越跟手、越小越稳 |
| `firstFrameTimeout` | 8 s | 无画面看门狗，超时上报 `no_video_frames` |

网格：360 用 72×36 段，180 用 48×32 段（`vrMakeSphereMesh`）。180 只铺正前方半球。

## 4. 交互

- 单击画面：显隐浮层（原生识别后经事件通道回传，避免与 Flutter 手势打架）
- 双击画面：回正视角（同时重取陀螺仪参考姿态）
- 拖动：按当前视野换算角速度，拖多少转多少
- 捏合：改水平视野（45°–110°），并写回偏好
- 浮层 4 秒无操作自动隐藏；暂停时不自动隐藏

## 5. 已知限制

1. **容器格式**：AVFoundation 只认 MP4/MOV/HLS。MKV 等格式的 VR 片源在 VR 模式下
   会报错，需要用普通模式播放（media_kit/libmpv 继续负责这些格式）。
2. **HDR**：帧输出固定取 BGRA（SDR）。HDR10 片源由系统做色调映射，观感可能与
   原片不一致。
3. **无空间音频**：AVPlayer 输出的是普通立体声，头动不做声场旋转。
4. **无投影元数据自动识别**：目前靠用户选模式（与参考 App 一致）。若要自动识别，
   需要解析 MP4 的 `sv3d`/`st3d` box，且要处理流式地址不支持 Range 的情况。
5. **逐帧开销**：BGRA 由 VideoToolbox 转换，4K 片源会有额外带宽/功耗；如遇掉帧可
   改回 `420v` 并在着色器里做 YUV→RGB。

## 6. 实机验证清单（本机无 Xcode，需在 macOS 上执行）

```bash
flutter pub get        # 触发 gen-l10n 生成新的 AppLocalizations
cd ios && pod install
flutter run -d <ios-device>
```

1. 打开任意影片 → 播放器顶栏出现 `VR` → 点开选「360 全景」。
2. 画面进入球面，拖动可转视角；捏合缩放视野。
3. 重点确认**浮层控件绘制在视频画面之上且可点击**（`UiKitView` 与 Flutter 覆盖层的
   合成行为必须在真机上确认一次；仓库里 `provider_login_page` 已有同类用法）。
3. iPhone 实机（非模拟器，模拟器无陀螺仪）切到「跟随陀螺仪」，转动设备视角跟随；
   停止转动时不漂移，双击回正。
4. 切「360 左右」「360 上下」画面应变成对应眼别（不再是左右压缩的半幅）。
5. 切「双眼分屏」应看到左右两屏。
6. 退出 VR：回到原播放器同一进度并续播；服务端续播记录连续（进度上报复用原链路）。
7. 用 MKV 片源验证：VR 模式给出错误提示且能退回到普通播放。
8. 内存/温度：4K 360 播放 10 分钟后，检查是否掉帧、发热是否可接受。

## 7. 后续可做

- 投影元数据自动识别（`sv3d`/`st3d`）+ 无效元数据时的模式提示
- 视口渲染分辨率随视野变化（远离中心降采样，省带宽）
- 头动声场（AVAudioEngine + HRTF）
- Android 对齐实现（Media3 Spherical 已是现成能力，接一层 PlatformView 即可）
