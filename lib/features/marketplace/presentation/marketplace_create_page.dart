import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/location/location_service.dart';
import 'package:mytogetherapp/core/media/picked_image.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/features/reviews/presentation/widgets/image_upload_bottom_sheet.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';
import 'widgets/marketplace_avatar.dart';

class MarketplaceCreatePage extends StatefulWidget {
  const MarketplaceCreatePage({super.key, this.post});

  /// When set, this screen edits that listing instead of creating one.
  final MarketplacePost? post;

  @override
  State<MarketplaceCreatePage> createState() => _MarketplaceCreatePageState();
}

class _KeptPhoto {
  final int id;
  final String url;

  const _KeptPhoto({required this.id, required this.url});
}

class _MarketplaceCreatePageState extends State<MarketplaceCreatePage> {
  final _repository = MarketplaceRepository();
  final _description = TextEditingController();
  final _price = TextEditingController();
  final _picker = ImagePicker();
  final List<_KeptPhoto> _kept = [];
  final List<PickedImage> _photos = [];
  bool _posting = false;

  bool get _editing => widget.post != null;
  int get _photoCount => _kept.length + _photos.length;
  bool get _canPublish =>
      _photoCount > 0 && _description.text.trim().isNotEmpty && !_posting;

  @override
  void initState() {
    super.initState();
    _description.addListener(_onTextChanged);
    final post = widget.post;
    if (post == null) return;
    _description.text = post.description;
    final price = post.price;
    if (price != null && price > 0) {
      _price.text = price == price.roundToDouble()
          ? price.toStringAsFixed(0)
          : price.toString();
    }
    _kept.addAll(
      post.photoItems
          .where((photo) => photo.id > 0)
          .map((photo) => _KeptPhoto(id: photo.id, url: photo.url)),
    );
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _description.removeListener(_onTextChanged);
    _description.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _addPhotos() async {
    if (_photoCount >= 6) {
      _toast(context.tr('marketplace.photo_limit'));
      return;
    }
    final action = await ImageUploadBottomSheet.show(context);
    if (action == null || !mounted) return;
    if (action == ImageUploadAction.camera) {
      await _pickFromCamera();
    } else if (action == ImageUploadAction.gallery) {
      await _pickFromGallery();
    }
  }

  Future<void> _pickFromCamera() async {
    if (_photoCount >= 6) {
      _toast(context.tr('marketplace.photo_limit'));
      return;
    }
    try {
      final photo = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 85,
      );
      if (photo != null) await _appendPicked([photo]);
    } catch (_) {
      if (mounted) _toast(context.tr('marketplace.photo_failed'));
    }
  }

  Future<void> _pickFromGallery() async {
    if (_photoCount >= 6) {
      _toast(context.tr('marketplace.photo_limit'));
      return;
    }
    try {
      final picked = await _picker.pickMultiImage(imageQuality: 85);
      await _appendPicked(picked);
    } catch (_) {
      if (mounted) _toast(context.tr('marketplace.photo_failed'));
    }
  }

  Future<void> _appendPicked(List<XFile> picked) async {
    if (picked.isEmpty || !mounted) return;
    final images = <PickedImage>[];
    try {
      for (final file in picked) {
        images.add(await PickedImage.fromXFile(file));
      }
    } catch (_) {
      if (mounted) _toast(context.tr('marketplace.photo_failed'));
      return;
    }
    if (!mounted) return;
    var trimmed = false;
    setState(() {
      _photos.addAll(images);
      final room = 6 - _kept.length;
      if (room <= 0) {
        if (_photos.isNotEmpty) trimmed = true;
        _photos.clear();
      } else if (_photos.length > room) {
        _photos.removeRange(room, _photos.length);
        trimmed = true;
      }
    });
    if (trimmed) _toast(context.tr('marketplace.photo_limit'));
  }

  Future<void> _publish() async {
    final text = _description.text.trim();
    if (_photoCount == 0) {
      _toast(context.tr('marketplace.need_photo'));
      return;
    }
    if (text.isEmpty) {
      _toast(context.tr('marketplace.need_text'));
      return;
    }
    final priceText = _price.text.trim().replaceAll(',', '');
    double? price;
    if (priceText.isNotEmpty) {
      price = double.tryParse(priceText);
      if (price == null || price < 0 || price > 100000000) {
        _toast(context.tr('marketplace.price_invalid'));
        return;
      }
    }
    setState(() => _posting = true);
    try {
      double? lat;
      double? lng;
      if (LocationService().hasRealPosition) {
        lat = LocationService().lat;
        lng = LocationService().lon;
      }
      if (_editing) {
        final originalIds = widget.post!.photoItems.map((photo) => photo.id);
        final keptIds = _kept.map((photo) => photo.id).toSet();
        final updated = await _repository.update(
          id: widget.post!.id,
          description: text,
          newPhotos: _photos,
          removePhotoIds: originalIds
              .where((id) => !keptIds.contains(id))
              .toList(),
          price: price,
        );
        if (!mounted) return;
        Navigator.pop(context, updated);
        return;
      }
      await _repository.create(
        description: text,
        photos: _photos,
        price: price,
        latitude: lat,
        longitude: lng,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (kDebugMode) debugPrint('marketplace create: $e');
      if (mounted) {
        setState(() => _posting = false);
        _toast(context.tr('marketplace.failed'));
      }
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final user = AuthService().currentUser;
    final userName = (user?.fullName.trim().isNotEmpty ?? false)
        ? user!.fullName.trim()
        : 'MyTogether';

    return PopScope(
      canPop: !_posting,
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(
              Icons.close_rounded,
              color: Color(0xFF111827),
              size: 24,
            ),
            onPressed: _posting ? null : () => Navigator.of(context).pop(),
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Container(height: 1, color: const Color(0xFFEAECEF)),
          ),
          title: Text(
            context.tr(_editing ? 'marketplace.edit' : 'marketplace.sell'),
            style: AppFonts.poppins(
              fontWeight: FontWeight.w700,
              fontSize: 17,
              color: const Color(0xFF111827),
            ),
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: Material(
                  color: Colors.transparent,
                  child: Ink(
                    decoration: BoxDecoration(
                      gradient: _canPublish
                          ? AppColors.primaryGradient
                          : AppColors.primaryGradientDisabled,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: _canPublish
                          ? [
                              BoxShadow(
                                color: AppColors.primary.withValues(alpha: 0.28),
                                blurRadius: 8,
                                offset: const Offset(0, 3),
                              ),
                            ]
                          : null,
                    ),
                    child: InkWell(
                      onTap: _posting ? null : _publish,
                      borderRadius: BorderRadius.circular(999),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 8,
                        ),
                        child: _posting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Text(
                                context.tr(
                                  _editing
                                      ? 'marketplace.save'
                                      : 'marketplace.publish',
                                ),
                                style: AppFonts.poppins(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: Colors.white,
                                ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: ListView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
                children: [
                  Row(
                    children: [
                      MarketplaceAvatar(
                        name: userName,
                        avatarUrl: user?.avatarUrl,
                        userId: user?.id,
                        size: 44,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              userName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppFonts.poppins(
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                                color: const Color(0xFF111827),
                              ),
                            ),
                            const SizedBox(height: 3),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.auto_awesome_rounded,
                                    size: 12,
                                    color: AppColors.primary,
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      context.tr('marketplace.title'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppFonts.poppins(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.primary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _description,
                    minLines: 4,
                    maxLines: 10,
                    maxLength: 2000,
                    style: AppFonts.poppins(
                      fontSize: 17.5,
                      height: 1.45,
                      color: const Color(0xFF111827),
                    ),
                    decoration: InputDecoration(
                      hintText: context.tr('marketplace.description_hint'),
                      hintStyle: AppFonts.poppins(
                        fontSize: 17.5,
                        color: const Color(0xFF9CA3AF),
                      ),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      counterStyle: AppFonts.poppins(
                        fontSize: 11,
                        color: const Color(0xFF9CA3AF),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_photoCount == 0)
                    InkWell(
                      onTap: _addPhotos,
                      borderRadius: BorderRadius.circular(18),
                      child: Ink(
                        height: 148,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: AppColors.primary.withValues(alpha: 0.22),
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: const BoxDecoration(
                                shape: BoxShape.circle,
                                gradient: AppColors.primaryGradient,
                              ),
                              child: const Icon(
                                PhosphorIcons.images,
                                size: 24,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Text(
                              context.tr('marketplace.add_photo'),
                              style: AppFonts.poppins(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                color: AppColors.primary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              context.tr('marketplace.photos_hint'),
                              textAlign: TextAlign.center,
                              style: AppFonts.poppins(
                                fontSize: 11.5,
                                color: const Color(0xFF6B7280),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    GridView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _photoCount < 6 ? _photoCount + 1 : 6,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                            childAspectRatio: 0.9,
                          ),
                      itemBuilder: (context, index) {
                        if (index < _kept.length) {
                          return _PhotoTile(
                            onRemove: () => setState(() => _kept.removeAt(index)),
                            child: CachedNetworkImage(
                              imageUrl: _kept[index].url,
                              fit: BoxFit.cover,
                            ),
                          );
                        }
                        final photoIndex = index - _kept.length;
                        if (photoIndex < _photos.length) {
                          return _PhotoTile(
                            onRemove: () =>
                                setState(() => _photos.removeAt(photoIndex)),
                            child: Image.memory(
                              _photos[photoIndex].bytes,
                              fit: BoxFit.cover,
                            ),
                          );
                        }
                        return InkWell(
                          onTap: _addPhotos,
                          borderRadius: BorderRadius.circular(14),
                          child: Ink(
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: AppColors.primary.withValues(
                                  alpha: 0.25,
                                ),
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(
                                  Icons.add_a_photo_outlined,
                                  color: AppColors.primary,
                                  size: 24,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '$_photoCount/6',
                                  style: AppFonts.poppins(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8F9FB),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFEAECEF)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          alignment: Alignment.center,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: AppColors.primaryGradient,
                          ),
                          child: Text(
                            '฿',
                            style: AppFonts.poppins(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _price,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            style: AppFonts.poppins(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFF111827),
                            ),
                            decoration: InputDecoration(
                              hintText:
                                  '${context.tr('marketplace.price')} (${context.tr('marketplace.price_hint')})',
                              hintStyle: AppFonts.poppins(
                                fontSize: 13.5,
                                color: const Color(0xFF9CA3AF),
                              ),
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 12,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: const BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: Color(0xFFEAECEF))),
              ),
              child: SafeArea(
                top: false,
                child: Row(
                  children: [
                    Text(
                      context.tr('marketplace.add_photo'),
                      style: AppFonts.poppins(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF374151),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '($_photoCount/6)',
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                    const Spacer(),
                    _DockActionButton(
                      icon: PhosphorIcons.imagesFill,
                      onTap: _pickFromGallery,
                    ),
                    const SizedBox(width: 10),
                    _DockActionButton(
                      icon: PhosphorIcons.cameraFill,
                      onTap: _pickFromCamera,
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
}

class _DockActionButton extends StatelessWidget {
  const _DockActionButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.primary.withValues(alpha: 0.1),
      shape: const CircleBorder(),
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: ShaderMask(
            shaderCallback: (bounds) =>
                AppColors.primaryGradient.createShader(bounds),
            child: Icon(icon, size: 22, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _PhotoTile extends StatelessWidget {
  const _PhotoTile({required this.child, required this.onRemove});

  final Widget child;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(14), child: child),
        Positioned(
          top: 5,
          right: 5,
          child: GestureDetector(
            onTap: onRemove,
            child: Container(
              width: 24,
              height: 24,
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}
