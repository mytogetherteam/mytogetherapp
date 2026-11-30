import 'package:flutter/material.dart';
import '../../features/auth/data/repositories/user_location_repository.dart';

/// Notifies a section when the user picks a new delivery location so it
/// reloads restaurants for that address.
mixin LocationRefreshMixin<T extends StatefulWidget> on State<T> {
  @override
  void initState() {
    super.initState();
    UserLocationRepository.instance.addListener(_onActiveLocationChanged);
  }

  @override
  void dispose() {
    UserLocationRepository.instance.removeListener(_onActiveLocationChanged);
    super.dispose();
  }

  void _onActiveLocationChanged() {
    if (!mounted) return;
    onActiveLocationChanged();
  }

  void onActiveLocationChanged();
}
