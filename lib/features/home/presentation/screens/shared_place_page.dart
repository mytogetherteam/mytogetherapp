import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import '../../data/models/place_dto.dart';
import '../../data/repositories/places_repository.dart';
import 'place_detail_page.dart';

/// Opens one place from a share link, after the phone has handed the link to the app.
class SharedPlacePage extends StatefulWidget {
  final int placeId;

  const SharedPlacePage({super.key, required this.placeId});

  @override
  State<SharedPlacePage> createState() => _SharedPlacePageState();
}

class _SharedPlacePageState extends State<SharedPlacePage> {
  PlaceDto? _place;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final place = await PlacesRepository.instance.fetchPlace(widget.placeId);
      if (!mounted) return;
      if (place == null) {
        setState(() => _failed = true);
        return;
      }
      setState(() => _place = place);
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final place = _place;
    if (place != null) return PlaceDetailPage(place: place);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        foregroundColor: Colors.black,
      ),
      body: SafeArea(
        child: _failed
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        context.tr('common.unavailable'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 16),
                      ),
                      const SizedBox(height: 16),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(context.tr('common.back')),
                      ),
                    ],
                  ),
                ),
              )
            : const Center(child: CircularProgressIndicator()),
      ),
    );
  }
}
