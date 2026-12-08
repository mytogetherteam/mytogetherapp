import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/location/location_service.dart';
import 'package:mytogetherapp/core/media/picked_image.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_post.dart';
import '../data/marketplace_repository.dart';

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

  @override
  void initState() {
    super.initState();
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

  @override
  void dispose() {
    _description.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _addPhotos() async {
    final List<XFile> picked;
    try {
      picked = await _picker.pickMultiImage(imageQuality: 85);
    } catch (_) {
      if (mounted) _toast(context.tr('marketplace.photo_failed'));
      return;
    }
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

  InputDecoration _fieldDecoration(String hint) {
    return InputDecoration(
      hintText: hint,
      filled: true,
      fillColor: AppColors.primary.withValues(alpha: 0.05),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
          color: AppColors.primary.withValues(alpha: 0.12),
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
          color: AppColors.primary.withValues(alpha: 0.16),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_posting,
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.white,
          elevation: 0,
          title: Text(
            context.tr(_editing ? 'marketplace.edit' : 'marketplace.sell'),
            style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 18),
          ),
        ),
        body: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [
            Text(
              context.tr('marketplace.photos'),
              style: AppFonts.poppins(
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr('marketplace.photos_hint'),
              style: AppFonts.poppins(
                fontSize: 12,
                color: Colors.grey.shade600,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 12),
            if (_photoCount == 0)
              InkWell(
                onTap: _addPhotos,
                borderRadius: BorderRadius.circular(20),
                child: Ink(
                  height: 168,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ShaderMask(
                        shaderCallback: (bounds) =>
                            AppColors.primaryGradient.createShader(bounds),
                        child: const Icon(
                          Icons.add_photo_alternate_rounded,
                          size: 36,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        context.tr('marketplace.add_photo'),
                        style: AppFonts.poppins(
                          fontWeight: FontWeight.w600,
                          color: AppColors.primary,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              SizedBox(
                height: 112,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (var i = 0; i < _kept.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: _PhotoTile(
                          onRemove: () => setState(() => _kept.removeAt(i)),
                          child: CachedNetworkImage(
                            imageUrl: _kept[i].url,
                            width: 112,
                            height: 112,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    for (var i = 0; i < _photos.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: _PhotoTile(
                          onRemove: () => setState(() => _photos.removeAt(i)),
                          child: Image.memory(
                            _photos[i].bytes,
                            width: 112,
                            height: 112,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    if (_photoCount < 6)
                      InkWell(
                        onTap: _addPhotos,
                        borderRadius: BorderRadius.circular(16),
                        child: Ink(
                          width: 112,
                          height: 112,
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: AppColors.primary.withValues(alpha: 0.28),
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.add_a_photo_outlined,
                                color: AppColors.primary,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '$_photoCount/6',
                                style: AppFonts.poppins(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 22),
            Text(
              context.tr('marketplace.description'),
              style: AppFonts.poppins(
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _description,
              minLines: 4,
              maxLines: 8,
              maxLength: 2000,
              decoration: _fieldDecoration(
                context.tr('marketplace.description_hint'),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr('marketplace.price'),
              style: AppFonts.poppins(
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: _fieldDecoration(
                context.tr('marketplace.price_hint'),
              ).copyWith(prefixText: '฿ '),
            ),
            const SizedBox(height: 24),
            Material(
              color: Colors.transparent,
              child: Ink(
                decoration: BoxDecoration(
                  gradient: _posting
                      ? AppColors.primaryGradientDisabled
                      : AppColors.primaryGradient,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: InkWell(
                  onTap: _posting ? null : _publish,
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(
                    height: 52,
                    child: Center(
                      child: Text(
                        context.tr(
                          _posting
                              ? (_editing
                                    ? 'marketplace.saving'
                                    : 'marketplace.publishing')
                              : (_editing
                                    ? 'marketplace.save'
                                    : 'marketplace.publish'),
                        ),
                        style: AppFonts.poppins(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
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
      children: [
        ClipRRect(borderRadius: BorderRadius.circular(16), child: child),
        Positioned(
          top: 4,
          right: 4,
          child: GestureDetector(
            onTap: onRemove,
            child: const CircleAvatar(
              radius: 12,
              backgroundColor: Colors.black54,
              child: Icon(Icons.close, size: 14, color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}
