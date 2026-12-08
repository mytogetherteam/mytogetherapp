import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import 'package:mytogetherapp/core/location/location_service.dart';
import 'package:mytogetherapp/core/media/picked_image.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';

import '../data/marketplace_repository.dart';

class MarketplaceCreatePage extends StatefulWidget {
  const MarketplaceCreatePage({super.key});

  @override
  State<MarketplaceCreatePage> createState() => _MarketplaceCreatePageState();
}

class _MarketplaceCreatePageState extends State<MarketplaceCreatePage> {
  final _repository = MarketplaceRepository();
  final _description = TextEditingController();
  final _price = TextEditingController();
  final _picker = ImagePicker();
  final List<PickedImage> _photos = [];
  bool _posting = false;

  @override
  void dispose() {
    _description.dispose();
    _price.dispose();
    super.dispose();
  }

  Future<void> _addPhotos() async {
    final picked = await _picker.pickMultiImage(imageQuality: 85);
    if (picked.isEmpty || !mounted) return;
    final images = <PickedImage>[];
    for (final file in picked) {
      images.add(await PickedImage.fromXFile(file));
    }
    if (!mounted) return;
    setState(() {
      _photos.addAll(images);
      if (_photos.length > 6) {
        _photos.removeRange(6, _photos.length);
      }
    });
  }

  Future<void> _publish() async {
    final text = _description.text.trim();
    if (_photos.isEmpty) {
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
      if (price == null || price < 0) {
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
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        elevation: 0,
        title: Text(
          context.tr('marketplace.sell'),
          style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 18),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
        children: [
          Text(
            context.tr('marketplace.photos'),
            style: AppFonts.poppins(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 108,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < _photos.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Stack(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Image.memory(
                            _photos[i].bytes,
                            width: 108,
                            height: 108,
                            fit: BoxFit.cover,
                          ),
                        ),
                        Positioned(
                          top: 4,
                          right: 4,
                          child: GestureDetector(
                            onTap: () => setState(() => _photos.removeAt(i)),
                            child: const CircleAvatar(
                              radius: 12,
                              backgroundColor: Colors.black54,
                              child: Icon(Icons.close, size: 14, color: Colors.white),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_photos.length < 6)
                  InkWell(
                    onTap: _addPhotos,
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      width: 108,
                      height: 108,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF6F6F8),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.add_a_photo_outlined, color: AppColors.primary),
                          const SizedBox(height: 6),
                          Text(
                            context.tr('marketplace.add_photo'),
                            textAlign: TextAlign.center,
                            style: AppFonts.poppins(fontSize: 11, color: Colors.grey.shade700),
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
            style: AppFonts.poppins(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _description,
            minLines: 4,
            maxLines: 8,
            maxLength: 2000,
            decoration: InputDecoration(
              hintText: context.tr('marketplace.description_hint'),
              filled: true,
              fillColor: const Color(0xFFF6F6F8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr('marketplace.price'),
            style: AppFonts.poppins(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              hintText: context.tr('marketplace.price_hint'),
              prefixText: '฿ ',
              filled: true,
              fillColor: const Color(0xFFF6F6F8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _posting ? null : _publish,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              minimumSize: const Size.fromHeight(52),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            child: Text(
              context.tr(_posting ? 'marketplace.publishing' : 'marketplace.publish'),
              style: AppFonts.poppins(fontWeight: FontWeight.w700, fontSize: 16, color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}
