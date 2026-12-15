import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/localization/app_translations.dart';
import '../../data/models/food_detail_dto.dart';
import '../../data/repositories/restaurant_repository.dart';
import 'menu_detail_page.dart';

/// Opens one dish from a share link, after the phone has handed the link to the app.
class SharedDishPage extends StatefulWidget {
  final int dishId;

  const SharedDishPage({super.key, required this.dishId});

  @override
  State<SharedDishPage> createState() => _SharedDishPageState();
}

class _SharedDishPageState extends State<SharedDishPage> {
  FoodDetailDto? _food;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final food =
          await RestaurantRepository.instance.getUserFoodById(widget.dishId);
      if (!mounted) return;
      if (food == null || food.id <= 0) {
        setState(() => _failed = true);
        return;
      }
      setState(() => _food = food);
    } catch (_) {
      if (!mounted) return;
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final food = _food;
    if (food != null) {
      return MenuDetailPage(
        id: food.id.toString(),
        restaurantId: food.shopId?.toString() ?? '',
        title: food.name,
        description: food.description ?? '',
        price: food.price,
        currency: food.currency,
        imagePath: food.imageUrl,
        restaurantName: food.shopName ?? '',
        isFavorite: food.isFavorite,
        isFlash: food.isFlash,
        flashEndsAt: food.flashEndsAt,
      );
    }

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
                        context.tr('food.no_longer_available'),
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
