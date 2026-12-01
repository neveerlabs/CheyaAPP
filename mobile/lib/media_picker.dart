import 'dart:async';
import 'dart:io';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:camera/camera.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photo_manager_image_provider/photo_manager_image_provider.dart';

import 'app_text.dart';

const _filePickerChannel = MethodChannel('com.neverlabs.cheya/file_picker');

Future<String?> importChatBackupJson() async {
  return _filePickerChannel.invokeMethod<String>('importChatBackup');
}

Future<bool> exportChatBackupJson(String contents) async =>
    await _filePickerChannel.invokeMethod<bool>('exportChatBackup', {
      'contents': contents,
    }) ??
    false;

class PickedMedia {
  const PickedMedia.fromAsset(this.asset)
    : file = null,
      fileName = null,
      mimeType = null,
      allowPreview = true;
  const PickedMedia.fromFile(
    this.file, {
    this.fileName,
    this.mimeType,
    this.allowPreview = true,
  }) : asset = null;

  final AssetEntity? asset;
  final File? file;
  final String? fileName;
  final String? mimeType;
  final bool allowPreview;

  String get id => asset?.id ?? file!.path;
  bool get isVideo =>
      asset?.type == AssetType.video ||
      mimeType?.startsWith('video/') == true ||
      _isVideoPath(file?.path ?? '');
  bool get isImage =>
      asset?.type == AssetType.image ||
      mimeType?.startsWith('image/') == true ||
      _isImagePath(file?.path ?? '');
  bool get isPreviewable => allowPreview && (isImage || isVideo);
  String get label =>
      asset?.title ?? fileName ?? file?.uri.pathSegments.last ?? 'Attachment';
}

Future<List<PickedMedia>?> showMediaGallery(BuildContext context) {
  return showModalBottomSheet<List<PickedMedia>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (_) => const _MediaGallerySheet(),
  );
}

Future<File?> openCameraCapture(BuildContext context) {
  return Navigator.of(context).push<File>(
    MaterialPageRoute<File>(builder: (_) => const CameraCaptureScreen()),
  );
}

Future<List<PickedMedia>?> openZArchiver(BuildContext context) async {
  try {
    final selected = await _filePickerChannel.invokeListMethod<Object?>(
      'pickFiles',
    );
    return selected
        ?.whereType<Map<Object?, Object?>>()
        .map(
          (item) => PickedMedia.fromFile(
            File(item['path']! as String),
            fileName: item['name'] as String?,
            mimeType: item['mimeType'] as String?,
            allowPreview: false,
          ),
        )
        .toList(growable: false);
  } on PlatformException catch (error) {
    if (!context.mounted) return null;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            error.code == 'FILE_PICKER_UNAVAILABLE'
                ? appText(
                    context,
                    'ZArchiver is not available on this device.',
                    'ZArchiver tidak tersedia di perangkat ini.',
                  )
                : '${appText(context, 'Could not select files', 'File gagal dipilih')}: ${error.message ?? error.code}',
          ),
        ),
      );
  } on MissingPluginException {
    if (!context.mounted) return null;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          appText(
            context,
            'File selection is unavailable.',
            'Pemilihan file tidak tersedia.',
          ),
        ),
      ),
    );
  }
  return null;
}

bool _isImagePath(String path) => const {
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.gif',
  '.heic',
  '.heif',
}.contains('.${path.split('.').last.toLowerCase()}');

bool _isVideoPath(String path) => const {
  '.mp4',
  '.mov',
  '.m4v',
  '.3gp',
  '.mkv',
  '.webm',
}.contains('.${path.split('.').last.toLowerCase()}');

class CameraCaptureScreen extends StatefulWidget {
  const CameraCaptureScreen({super.key});

  @override
  State<CameraCaptureScreen> createState() => _CameraCaptureScreenState();
}

class _CameraCaptureScreenState extends State<CameraCaptureScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  int _cameraIndex = 0;
  File? _capturedPhoto;
  String? _errorMessage;
  bool _initializing = true;
  bool _takingPhoto = false;
  bool _torchEnabled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_initializeCamera());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      if (controller != null && controller.value.isInitialized) {
        unawaited(controller.dispose());
      }
      _controller = null;
    } else if (state == AppLifecycleState.resumed &&
        _controller == null &&
        _capturedPhoto == null) {
      unawaited(_initializeCamera());
    }
  }

  Future<void> _initializeCamera({int? index}) async {
    if (!mounted) return;
    setState(() {
      _initializing = true;
      _errorMessage = null;
    });
    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
        if (!mounted) return;
        final rearCameraIndex = _cameras.indexWhere(
          (camera) => camera.lensDirection == CameraLensDirection.back,
        );
        if (rearCameraIndex >= 0) _cameraIndex = rearCameraIndex;
      }
      if (_cameras.isEmpty) {
        final noCameraMessage = appText(
          context,
          'No camera is available.',
          'Kamera tidak tersedia.',
        );
        throw CameraException('NoCamera', noCameraMessage);
      }
      if (index != null) _cameraIndex = index;
      final oldController = _controller;
      _controller = null;
      await oldController?.dispose();
      final controller = CameraController(
        _cameras[_cameraIndex],
        ResolutionPreset.max,
        enableAudio: false,
      );
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _controller = controller;
        _initializing = false;
        _torchEnabled = false;
      });
    } on CameraException catch (error) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage = _cameraErrorMessage(error);
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage =
            error.message ??
            appText(
              context,
              'Camera could not be opened.',
              'Kamera tidak dapat dibuka.',
            );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _errorMessage =
            '${appText(context, 'Camera could not be opened', 'Kamera tidak dapat dibuka')}: $error';
      });
    }
  }

  String _cameraErrorMessage(CameraException error) => switch (error.code) {
    'CameraAccessDenied' => appText(
      context,
      'Allow camera access to take a photo.',
      'Izinkan akses kamera untuk mengambil foto.',
    ),
    'CameraAccessDeniedWithoutPrompt' => appText(
      context,
      'Enable camera access for Cheya in device settings.',
      'Aktifkan akses kamera Cheya di pengaturan perangkat.',
    ),
    'NoCamera' => appText(
      context,
      'No camera is available on this device.',
      'Kamera tidak tersedia di perangkat ini.',
    ),
    _ =>
      error.description ??
          appText(
            context,
            'Camera could not be opened.',
            'Kamera tidak dapat dibuka.',
          ),
  };

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _initializing || _takingPhoto) return;
    final currentDirection = _cameras[_cameraIndex].lensDirection;
    final targetDirection = currentDirection == CameraLensDirection.front
        ? CameraLensDirection.back
        : CameraLensDirection.front;
    final targetIndex = _cameras.indexWhere(
      (camera) => camera.lensDirection == targetDirection,
    );
    if (targetIndex < 0) return;
    final nextIndex = targetIndex;
    await _initializeCamera(index: nextIndex);
  }

  bool get _hasRearCamera =>
      _cameras.isEmpty ||
      _cameras[_cameraIndex].lensDirection == CameraLensDirection.back;

  Future<void> _toggleTorch() async {
    final controller = _controller;
    if (!_hasRearCamera ||
        controller == null ||
        !controller.value.isInitialized) {
      return;
    }
    final turnOn = !_torchEnabled;
    try {
      await controller.setFlashMode(turnOn ? FlashMode.torch : FlashMode.off);
      if (mounted) setState(() => _torchEnabled = turnOn);
    } on CameraException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.description ??
                appText(
                  context,
                  'Flash is not available.',
                  'Lampu kilat tidak tersedia.',
                ),
          ),
        ),
      );
    }
  }

  Future<void> _focusAtViewportPoint(
    Offset point,
    Size viewportSize,
    double previewAspectRatio,
  ) async {
    final controller = _controller;
    if (!_hasRearCamera ||
        controller == null ||
        !controller.value.isInitialized) {
      return;
    }
    final scale =
        (viewportSize.width / (viewportSize.height * previewAspectRatio))
            .clamp(1.0, double.infinity)
            .toDouble();
    final displayedSize = Size(
      viewportSize.height * previewAspectRatio * scale,
      viewportSize.height * scale,
    );
    final normalizedPoint = Offset(
      ((point.dx - (viewportSize.width - displayedSize.width) / 2) /
              displayedSize.width)
          .clamp(0.0, 1.0)
          .toDouble(),
      ((point.dy - (viewportSize.height - displayedSize.height) / 2) /
              displayedSize.height)
          .clamp(0.0, 1.0)
          .toDouble(),
    );
    try {
      await controller.setFocusPoint(normalizedPoint);
    } on CameraException catch (error) {
      debugPrint('Camera focus point unavailable: ${error.code}');
    }
  }

  Future<void> _takePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _takingPhoto) {
      return;
    }
    setState(() => _takingPhoto = true);
    try {
      final photo = await controller.takePicture();
      if (!mounted) return;
      setState(() {
        _capturedPhoto = File(photo.path);
        _takingPhoto = false;
      });
    } on CameraException catch (error) {
      if (!mounted) return;
      setState(() => _takingPhoto = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.description ??
                appText(
                  context,
                  'Could not take photo.',
                  'Foto tidak dapat diambil.',
                ),
          ),
        ),
      );
    }
  }

  Future<void> _retakePhoto() async {
    setState(() => _capturedPhoto = null);
    await _initializeCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_controller?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final photo = _capturedPhoto;
    return Scaffold(
      key: const ValueKey('camera-capture-screen'),
      backgroundColor: const Color(0xFF08090B),
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: photo != null
                  ? Image.file(photo, fit: BoxFit.cover)
                  : _cameraPreview(),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 24,
              child: photo == null
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _CameraCircleButton(
                            key: const ValueKey('camera-switch-button'),
                            icon: CupertinoIcons.camera_rotate,
                            onPressed: _switchCamera,
                          ),
                          GestureDetector(
                            key: const ValueKey('camera-shutter-button'),
                            onTap: _takePhoto,
                            child: Container(
                              width: 76,
                              height: 76,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white,
                                  width: 5,
                                ),
                                color: Colors.white.withValues(alpha: 0.18),
                              ),
                              child: Center(
                                child: Container(
                                  width: 58,
                                  height: 58,
                                  decoration: const BoxDecoration(
                                    color: Colors.white,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_hasRearCamera)
                            _CameraCircleButton(
                              key: const ValueKey('camera-flash-button'),
                              icon: _torchEnabled
                                  ? CupertinoIcons.bolt_fill
                                  : CupertinoIcons.bolt_slash_fill,
                              onPressed: _toggleTorch,
                            )
                          else
                            const SizedBox(width: 48),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton(
                            key: const ValueKey('camera-retake-button'),
                            onPressed: _retakePhoto,
                            child: Text(
                              appText(context, 'Retake', 'Ulangi'),
                              style: TextStyle(color: Colors.white),
                            ),
                          ),
                          FilledButton(
                            key: const ValueKey('camera-use-photo-button'),
                            onPressed: () => Navigator.of(context).pop(photo),
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.black,
                              shape: const StadiumBorder(),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 13,
                              ),
                            ),
                            child: Text(
                              appText(context, 'Use photo', 'Gunakan foto'),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cameraPreview() {
    final controller = _controller;
    if (_initializing) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }
    if (controller != null && controller.value.isInitialized) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final isPortrait =
              MediaQuery.orientationOf(context) == Orientation.portrait;
          final previewAspectRatio = isPortrait
              ? 1 / controller.value.aspectRatio
              : controller.value.aspectRatio;
          final previewHeight = constraints.maxHeight;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) => unawaited(
              _focusAtViewportPoint(
                details.localPosition,
                constraints.biggest,
                previewAspectRatio,
              ),
            ),
            child: ClipRect(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: previewHeight * previewAspectRatio,
                  height: previewHeight,
                  child: CameraPreview(controller),
                ),
              ),
            ),
          );
        },
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(CupertinoIcons.camera, color: Colors.white70, size: 44),
            const SizedBox(height: 16),
            Text(
              _errorMessage ??
                  appText(
                    context,
                    'Camera unavailable.',
                    'Kamera tidak tersedia.',
                  ),
              key: const ValueKey('camera-error-message'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 14),
            TextButton(
              onPressed: _initializeCamera,
              child: Text(appText(context, 'Try again', 'Coba lagi')),
            ),
          ],
        ),
      ),
    );
  }
}

class _CameraCircleButton extends StatelessWidget {
  const _CameraCircleButton({
    super.key,
    required this.icon,
    required this.onPressed,
  });

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x66000000),
      shape: const CircleBorder(),
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, color: Colors.white, size: 21),
      ),
    );
  }
}

class _MediaGallerySheet extends StatefulWidget {
  const _MediaGallerySheet();

  @override
  State<_MediaGallerySheet> createState() => _MediaGallerySheetState();
}

class _MediaGallerySheetState extends State<_MediaGallerySheet> {
  static const _minSheetSize = 0.4;
  static const _initialSheetSize = 0.66;
  static const _maxSheetSize = 0.96;

  final _assets = <AssetEntity>[];
  final _selected = <String, AssetEntity>{};
  final _sheetController = DraggableScrollableController();
  ScrollController? _galleryScrollController;
  AssetPathEntity? _recentAlbum;
  String? _errorMessage;
  bool _loading = true;
  bool _hasMore = true;
  int _page = 0;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadGallery());
  }

  @override
  void dispose() {
    _galleryScrollController?.removeListener(_onScroll);
    _sheetController.dispose();
    super.dispose();
  }

  void _resizeSheetFromHandle(DragUpdateDetails details) {
    if (!_sheetController.isAttached) return;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final nextSize =
        (_sheetController.size - details.primaryDelta! / screenHeight)
            .clamp(_minSheetSize, _maxSheetSize)
            .toDouble();
    _sheetController.jumpTo(nextSize);
  }

  void _finishHandleDrag(DragEndDetails details) {
    if (!_sheetController.isAttached) return;
    final velocity = details.primaryVelocity ?? 0;
    final currentSize = _sheetController.size;
    if (velocity > 600 && currentSize <= _minSheetSize + 0.02) {
      Navigator.of(context).pop();
      return;
    }

    if (velocity.abs() < 600) return;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final targetSize = (currentSize - velocity / screenHeight * 0.12)
        .clamp(_minSheetSize, _maxSheetSize)
        .toDouble();
    if (targetSize <= _minSheetSize + 0.01 && velocity > 0) {
      Navigator.of(context).pop();
      return;
    }
    unawaited(
      _sheetController.animateTo(
        targetSize,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _onScroll() {
    final controller = _galleryScrollController;
    if (controller == null ||
        !controller.hasClients ||
        _loadingMore ||
        !_hasMore) {
      return;
    }
    if (controller.position.extentAfter < 300) {
      unawaited(_loadMore());
    }
  }

  Future<void> _loadGallery() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final permission = await PhotoManager.requestPermissionExtend();
      if (!permission.hasAccess) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _errorMessage = appText(
            context,
            'Allow photo and video access to browse your gallery.',
            'Izinkan akses foto dan video untuk melihat galeri.',
          );
        });
        return;
      }
      final albums = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        hasAll: true,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: const [OrderOption(asc: false)],
        ),
      );
      if (albums.isEmpty) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _recentAlbum = null;
          _hasMore = false;
        });
        return;
      }
      _recentAlbum = albums.first;
      _assets.clear();
      _page = 0;
      _hasMore = true;
      await _loadMore();
      if (mounted) setState(() => _loading = false);
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage =
            error.message ??
            appText(
              context,
              'Could not load your gallery.',
              'Galeri tidak dapat dimuat.',
            );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage =
            '${appText(context, 'Could not load your gallery', 'Galeri tidak dapat dimuat')}: $error';
      });
    }
  }

  Future<void> _loadMore() async {
    final album = _recentAlbum;
    if (album == null || _loadingMore || !_hasMore) return;
    _loadingMore = true;
    try {
      final next = await album.getAssetListPaged(
        page: _page,
        size: 60,
        type: RequestType.common,
      );
      if (!mounted) return;
      setState(() {
        _assets.addAll(next);
        _page++;
        _hasMore = next.length == 60;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage =
            error.message ??
            appText(
              context,
              'Could not load more media.',
              'Media tambahan tidak dapat dimuat.',
            );
        _hasMore = false;
      });
    } finally {
      _loadingMore = false;
      if (mounted) setState(() {});
    }
  }

  void _toggleSelection(AssetEntity asset) {
    setState(() {
      if (_selected.containsKey(asset.id)) {
        _selected.remove(asset.id);
      } else {
        _selected[asset.id] = asset;
      }
    });
  }

  Future<void> _previewSelected() async {
    final selected = _selected.values.toList(growable: false);
    if (selected.isEmpty) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MediaPreviewScreen(
          media: selected.map(PickedMedia.fromAsset).toList(growable: false),
        ),
      ),
    );
  }

  void _completeSelection() {
    Navigator.of(
      context,
    ).pop(_selected.values.map(PickedMedia.fromAsset).toList(growable: false));
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected.values.toList(growable: false);
    return DraggableScrollableSheet(
      key: const ValueKey('gallery-sheet'),
      controller: _sheetController,
      expand: false,
      initialChildSize: _initialSheetSize,
      minChildSize: _minSheetSize,
      maxChildSize: _maxSheetSize,
      shouldCloseOnMinExtent: true,
      builder: (context, scrollController) {
        final colors = Theme.of(context).colorScheme;
        if (!identical(_galleryScrollController, scrollController)) {
          _galleryScrollController?.removeListener(_onScroll);
          _galleryScrollController = scrollController..addListener(_onScroll);
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceContainerLowest,
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: Column(
            children: [
              _galleryDragHandle(colors.outlineVariant),
              Expanded(child: _galleryContent(scrollController)),
              if (selected.isNotEmpty) _selectionFooter(selected),
            ],
          ),
        );
      },
    );
  }

  Widget _galleryDragHandle(Color color) {
    return GestureDetector(
      key: const ValueKey('gallery-drag-handle'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: _resizeSheetFromHandle,
      onVerticalDragEnd: _finishHandleDrag,
      child: SizedBox(
        height: 22,
        width: double.infinity,
        child: Center(
          child: Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      ),
    );
  }

  Widget _galleryContent(ScrollController scrollController) {
    final colors = Theme.of(context).colorScheme;
    return CustomScrollView(
      key: const ValueKey('gallery-media-scroll-view'),
      controller: scrollController,
      slivers: [
        if (_loading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else if (_errorMessage case final errorMessage?)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.photo_on_rectangle,
                      color: colors.onSurfaceVariant,
                      size: 38,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      errorMessage,
                      key: const ValueKey('gallery-error-message'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.onSurfaceVariant,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: PhotoManager.openSetting,
                      child: Text(
                        appText(context, 'Open settings', 'Buka pengaturan'),
                      ),
                    ),
                    TextButton(
                      onPressed: _loadGallery,
                      child: Text(appText(context, 'Try again', 'Coba lagi')),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (_assets.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    CupertinoIcons.photo,
                    color: colors.onSurfaceVariant,
                    size: 42,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    appText(
                      context,
                      'No photos or videos yet',
                      'Belum ada foto atau video',
                    ),
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          SliverGrid(
            key: const ValueKey('gallery-media-grid'),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 3,
              mainAxisSpacing: 3,
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              if (index == _assets.length) {
                return const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                );
              }
              final asset = _assets[index];
              return _GalleryAssetTile(
                asset: asset,
                selectedIndex: _selectionIndex(asset),
                onPreview: () => _previewAsset(asset),
                onSelect: () => _toggleSelection(asset),
              );
            }, childCount: _assets.length + (_hasMore ? 1 : 0)),
          ),
      ],
    );
  }

  int? _selectionIndex(AssetEntity asset) {
    final index = _selected.keys.toList().indexOf(asset.id);
    return index < 0 ? null : index + 1;
  }

  Future<void> _previewAsset(AssetEntity asset) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) =>
            MediaPreviewScreen(media: [PickedMedia.fromAsset(asset)]),
      ),
    );
  }

  Widget _selectionFooter(List<AssetEntity> selected) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.fromLTRB(
        18,
        8,
        18,
        8 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Row(
        children: [
          TextButton.icon(
            key: const ValueKey('gallery-preview-selected'),
            onPressed: _previewSelected,
            style: TextButton.styleFrom(
              foregroundColor: colors.primary,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
            ),
            icon: const Icon(CupertinoIcons.photo_on_rectangle, size: 22),
            label: Text(appText(context, 'View selected', 'Lihat pilihan')),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton(
              key: const ValueKey('gallery-confirm-selection'),
              onPressed: _completeSelection,
              style: FilledButton.styleFrom(
                backgroundColor: colors.primary,
                foregroundColor: colors.onPrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              child: Text(
                appText(
                  context,
                  'Add (${selected.length})',
                  'Tambahkan (${selected.length})',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GalleryAssetTile extends StatelessWidget {
  const _GalleryAssetTile({
    required this.asset,
    required this.selectedIndex,
    required this.onPreview,
    required this.onSelect,
  });

  final AssetEntity asset;
  final int? selectedIndex;
  final VoidCallback onPreview;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isSelected = selectedIndex != null;
    return GestureDetector(
      onTap: onPreview,
      child: Stack(
        fit: StackFit.expand,
        children: [
          AssetEntityImage(
            asset,
            isOriginal: false,
            thumbnailSize: const ThumbnailSize.square(360),
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => ColoredBox(
              color: colors.surfaceContainerHigh,
              child: Icon(CupertinoIcons.photo, color: colors.onSurfaceVariant),
            ),
          ),
          if (asset.type == AssetType.video)
            Positioned(
              left: 7,
              bottom: 7,
              child: Row(
                children: [
                  const Icon(
                    CupertinoIcons.play_fill,
                    color: Colors.white,
                    size: 12,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    _formatDuration(asset.duration),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 4, color: Colors.black)],
                    ),
                  ),
                ],
              ),
            ),
          Positioned(
            right: 7,
            top: 7,
            child: GestureDetector(
              key: ValueKey('gallery-select-${asset.id}'),
              behavior: HitTestBehavior.opaque,
              onTap: onSelect,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isSelected
                      ? colors.primary
                      : Colors.black.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                  border: isSelected
                      ? null
                      : Border.all(color: Colors.white, width: 2),
                ),
                child: isSelected
                    ? Icon(
                        CupertinoIcons.check_mark,
                        color: colors.onPrimary,
                        size: 17,
                      )
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _formatDuration(int seconds) {
  final minutes = seconds ~/ 60;
  final remainingSeconds = seconds % 60;
  return '$minutes:${remainingSeconds.toString().padLeft(2, '0')}';
}

class MediaPreviewScreen extends StatefulWidget {
  const MediaPreviewScreen({super.key, required this.media});

  final List<PickedMedia> media;

  @override
  State<MediaPreviewScreen> createState() => _MediaPreviewScreenState();
}

class _MediaPreviewScreenState extends State<MediaPreviewScreen> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('media-preview-screen'),
      backgroundColor: const Color(0xFF08090B),
      body: Stack(
        children: [
          PageView.builder(
            key: const ValueKey('media-preview-page-view'),
            itemCount: widget.media.length,
            onPageChanged: (index) => setState(() => _index = index),
            itemBuilder: (context, index) => _MediaPreviewItem(
              key: ValueKey('media-preview-item-$index'),
              media: widget.media[index],
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('media-preview-close'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    color: Colors.white,
                    icon: const Icon(CupertinoIcons.xmark),
                  ),
                  Expanded(
                    child: Center(
                      child: Text(
                        appText(
                          context,
                          '${_index + 1} of ${widget.media.length}',
                          '${_index + 1} dari ${widget.media.length}',
                        ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 48),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MediaPreviewItem extends StatefulWidget {
  const _MediaPreviewItem({super.key, required this.media});

  final PickedMedia media;

  @override
  State<_MediaPreviewItem> createState() => _MediaPreviewItemState();
}

class _MediaPreviewItemState extends State<_MediaPreviewItem> {
  Player? _player;
  VideoController? _videoController;
  StreamSubscription<String>? _errorSubscription;
  String? _mediaUrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.media.isVideo) unawaited(_initializeVideo());
  }

  Future<void> _initializeVideo() async {
    try {
      MediaKit.ensureInitialized();
      final asset = widget.media.asset;
      final file = widget.media.file ?? await asset?.originFile;
      final mediaUrl = await asset?.getMediaUrl();
      if (!mounted) return;
      _mediaUrl = mediaUrl;
      final uri = file?.uri.toString() ?? mediaUrl;
      if (uri == null) {
        throw StateError(
          appText(
            context,
            'This video is unavailable.',
            'Video ini tidak tersedia.',
          ),
        );
      }

      final player = Player();
      final videoController = VideoController(
        player,
        configuration: const VideoControllerConfiguration(hwdec: 'no'),
      );
      _player = player;
      _videoController = videoController;
      _errorSubscription = player.stream.error.listen((message) {
        if (mounted) setState(() => _error = message);
      });
      setState(() {});
      await player.open(Media(uri), play: true);
    } on Object catch (error, stackTrace) {
      debugPrint('Video preview initialization failed: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _error = appText(
            context,
            'This video could not be played on this device.',
            'Video ini tidak dapat diputar di perangkat ini.',
          );
        });
      }
    }
  }

  Future<void> _openVideoExternally() async {
    final mediaUrl = _mediaUrl;
    if (mediaUrl == null) return;
    try {
      await AndroidIntent(
        action: 'android.intent.action.VIEW',
        data: mediaUrl,
        type: 'video/*',
        flags: const [Flag.FLAG_GRANT_READ_URI_PERMISSION],
      ).launch();
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.message ??
                appText(
                  context,
                  'No video player is available on this device.',
                  'Pemutar video tidak tersedia di perangkat ini.',
                ),
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    unawaited(_errorSubscription?.cancel());
    unawaited(_player?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.media.isVideo) {
      final player = _player;
      final controller = _videoController;
      if (_error != null) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              if (_mediaUrl != null)
                TextButton(
                  onPressed: _openVideoExternally,
                  child: Text(
                    appText(
                      context,
                      'Open in another video player',
                      'Buka di pemutar video lain',
                    ),
                  ),
                ),
            ],
          ),
        );
      }
      if (player == null || controller == null) {
        return const Center(
          child: CircularProgressIndicator(color: Colors.white),
        );
      }
      return Center(child: _VideoPreviewSurface(controller: controller));
    }

    final file = widget.media.file;
    if (file != null) {
      if (!widget.media.isImage) {
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(CupertinoIcons.doc, color: Colors.white, size: 64),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  widget.media.label,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        );
      }
      return _ResettableInteractiveMedia(
        child: Center(
          child: Image.file(
            file,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Center(
              child: Text(
                appText(
                  context,
                  'Could not preview this file.',
                  'File ini tidak dapat dipratinjau.',
                ),
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ),
      );
    }
    final asset = widget.media.asset;
    if (asset == null) {
      return Center(
        child: Text(
          appText(context, 'Media unavailable', 'Media tidak tersedia'),
          style: const TextStyle(color: Colors.white),
        ),
      );
    }
    return _ResettableInteractiveMedia(
      child: Center(
        child: AssetEntityImage(
          asset,
          isOriginal: true,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => Center(
            child: Text(
              appText(
                context,
                'Could not preview this media.',
                'Media ini tidak dapat dipratinjau.',
              ),
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}

class _ResettableInteractiveMedia extends StatefulWidget {
  const _ResettableInteractiveMedia({required this.child});

  final Widget child;

  @override
  State<_ResettableInteractiveMedia> createState() =>
      _ResettableInteractiveMediaState();
}

class _ResettableInteractiveMediaState
    extends State<_ResettableInteractiveMedia> {
  final _transformationController = TransformationController();
  int _activePointers = 0;

  void _onPointerDown(PointerDownEvent _) => _activePointers++;

  void _onPointerUp(PointerEvent _) {
    _activePointers = (_activePointers - 1).clamp(0, 10).toInt();
    if (_activePointers == 0) {
      _transformationController.value = Matrix4.identity();
    }
  }

  @override
  void dispose() {
    _transformationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerUp,
      child: InteractiveViewer(
        transformationController: _transformationController,
        minScale: 1,
        maxScale: 6,
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

class _VideoPreviewSurface extends StatefulWidget {
  const _VideoPreviewSurface({required this.controller});

  final VideoController controller;

  @override
  State<_VideoPreviewSurface> createState() => _VideoPreviewSurfaceState();
}

class _VideoPreviewSurfaceState extends State<_VideoPreviewSurface> {
  Offset _doubleTapPosition = Offset.zero;
  Timer? _feedbackTimer;
  bool _showFeedback = false;
  bool _playbackFeedbackIsPlaying = true;
  int? _seekFeedbackDirection;

  void _showPlaybackFeedback(bool isPlaying) {
    _feedbackTimer?.cancel();
    setState(() {
      _showFeedback = true;
      _playbackFeedbackIsPlaying = isPlaying;
      _seekFeedbackDirection = null;
    });
    _hideFeedbackAfterDelay();
  }

  void _showSeekFeedback(int direction) {
    _feedbackTimer?.cancel();
    setState(() {
      _showFeedback = true;
      _seekFeedbackDirection = direction;
    });
    _hideFeedbackAfterDelay();
  }

  void _hideFeedbackAfterDelay() {
    _feedbackTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _showFeedback = false);
    });
  }

  Future<void> _togglePlayback() async {
    final player = widget.controller.player;
    final willPlay = !player.state.playing;
    _showPlaybackFeedback(willPlay);
    try {
      if (!willPlay) {
        await player.pause();
      } else {
        await player.play();
      }
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${appText(context, 'Could not control video playback', 'Pemutaran video gagal dikendalikan')}: $error',
          ),
        ),
      );
    }
  }

  Future<void> _seekBy(Duration delta) async {
    final player = widget.controller.player;
    final direction = delta.isNegative ? -1 : 1;
    _showSeekFeedback(direction);
    final target = player.state.position + delta;
    final boundedMilliseconds = target.inMilliseconds.clamp(
      0,
      player.state.duration.inMilliseconds,
    );
    try {
      await player.seek(Duration(milliseconds: boundedMilliseconds));
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${appText(context, 'Could not seek this video', 'Posisi video gagal diubah')}: $error',
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final seekDirection = _seekFeedbackDirection;
        final feedback = seekDirection != null
            ? _VideoPreviewFeedback(
                key: ValueKey('video-seek-feedback-$seekDirection'),
                icon: seekDirection < 0
                    ? Icons.replay_5_rounded
                    : Icons.forward_5_rounded,
                alignment: seekDirection < 0
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                testKey: seekDirection < 0
                    ? const ValueKey('video-seek-backward-feedback')
                    : const ValueKey('video-seek-forward-feedback'),
              )
            : _VideoPreviewFeedback(
                key: ValueKey(
                  'video-playback-feedback-$_playbackFeedbackIsPlaying',
                ),
                icon: _playbackFeedbackIsPlaying
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                testKey: const ValueKey('video-playback-feedback'),
              );
        return GestureDetector(
          key: const ValueKey('video-preview-surface'),
          behavior: HitTestBehavior.opaque,
          onTap: _togglePlayback,
          onDoubleTapDown: (details) =>
              _doubleTapPosition = details.localPosition,
          onDoubleTap: () {
            final direction = _doubleTapPosition.dx < constraints.maxWidth / 2
                ? -5
                : 5;
            unawaited(_seekBy(Duration(seconds: direction)));
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              _ResettableInteractiveMedia(
                child: SizedBox(
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  child: Video(
                    controller: widget.controller,
                    controls: (_) => const SizedBox.shrink(),
                    fit: BoxFit.contain,
                  ),
                ),
              ),
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showFeedback ? 1 : 0,
                  duration: const Duration(milliseconds: 160),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    child: feedback,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _VideoPreviewFeedback extends StatelessWidget {
  const _VideoPreviewFeedback({
    super.key,
    required this.icon,
    required this.testKey,
    this.alignment = Alignment.center,
  });

  final IconData icon;
  final Key testKey;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 48),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.58),
            shape: BoxShape.circle,
          ),
          child: SizedBox(
            key: testKey,
            width: 72,
            height: 72,
            child: Icon(icon, color: Colors.white, size: 44),
          ),
        ),
      ),
    );
  }
}

Widget buildMediaThumbnail(
  BuildContext context,
  PickedMedia media, {
  double size = 54,
}) {
  final file = media.file;
  final asset = media.asset;
  return ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: SizedBox(
      width: size,
      height: size,
      child: file != null && media.isImage && media.allowPreview
          ? Image.file(file, fit: BoxFit.cover)
          : asset != null
          ? AssetEntityImage(
              asset,
              isOriginal: false,
              thumbnailSize: const ThumbnailSize.square(180),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => ColoredBox(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: Icon(
                  CupertinoIcons.photo,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : _fileThumbnail(context, media, size),
    ),
  );
}

Widget _fileThumbnail(BuildContext context, PickedMedia media, double size) {
  final extension = media.label.contains('.')
      ? media.label.split('.').last.toUpperCase()
      : 'FILE';
  final colors = Theme.of(context).colorScheme;
  return ColoredBox(
    color: colors.surfaceContainerHigh,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(
          media.isVideo ? Icons.play_circle_outline : _fileTypeIcon(extension),
          color: media.isVideo ? colors.primary : colors.onSurfaceVariant,
          size: size * 0.34,
        ),
        if (!media.isVideo || !media.allowPreview) ...[
          const SizedBox(height: 3),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              media.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.onSurfaceVariant,
                fontSize: 8,
                height: 1.1,
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

IconData _fileTypeIcon(String extension) => switch (extension) {
  'PDF' => Icons.picture_as_pdf,
  'ZIP' || 'RAR' || '7Z' || 'TAR' || 'GZ' => Icons.folder_zip_outlined,
  'MP3' || 'WAV' || 'M4A' || 'AAC' || 'FLAC' || 'OGG' => Icons.audiotrack,
  'XLS' || 'XLSX' || 'CSV' || 'ODS' => Icons.table_chart_outlined,
  'PPT' || 'PPTX' || 'KEY' => Icons.slideshow_outlined,
  'DOC' || 'DOCX' || 'TXT' || 'RTF' || 'ODT' => Icons.description_outlined,
  'JS' ||
  'TS' ||
  'HTML' ||
  'CSS' ||
  'JSON' ||
  'XML' ||
  'PY' ||
  'DART' => Icons.code,
  _ => Icons.insert_drive_file_outlined,
};
