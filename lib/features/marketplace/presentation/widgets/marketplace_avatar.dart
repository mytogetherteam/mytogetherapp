import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:mytogetherapp/core/auth/auth_service.dart';
import 'package:mytogetherapp/core/theme/app_colors.dart';
import 'package:mytogetherapp/core/theme/app_fonts.dart';
import 'package:mytogetherapp/core/utils/file_url_util.dart';

/// Circular marketplace user avatar with automatic fallback to initial letter.
class MarketplaceAvatar extends StatelessWidget {
  const MarketplaceAvatar({
    super.key,
    required this.name,
    this.avatarUrl,
    this.userId,
    this.size = 24,
  });

  final String name;
  final String? avatarUrl;
  final int? userId;
  final double size;

  String _resolveUrl() {
    final direct = avatarUrl?.trim() ?? '';
    if (direct.isNotEmpty) return FileUrlUtil.resolve(direct);
    final me = AuthService().currentUser;
    if (userId != null && me != null && userId == me.id) {
      return FileUrlUtil.resolve(me.avatarUrl);
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    final initial = trimmed.isEmpty
        ? 'M'
        : trimmed.substring(0, 1).toUpperCase();
    final resolved = _resolveUrl();

    Widget fallback() => Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.primary.withValues(alpha: 0.12),
      ),
      child: Text(
        initial,
        style: AppFonts.poppins(
          fontSize: size * 0.45,
          fontWeight: FontWeight.w700,
          color: AppColors.primary,
          height: 1.0,
        ),
      ),
    );

    if (resolved.isEmpty) return fallback();

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFFF3F4F6),
        border: Border.all(
          color: Colors.black.withValues(alpha: 0.06),
          width: 0.6,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: CachedNetworkImage(
        imageUrl: resolved,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, _) => fallback(),
        errorWidget: (_, _, _) => fallback(),
      ),
    );
  }
}
