import 'package:mytogetherapp/core/theme/app_fonts.dart';
import "dart:async";
import "package:mytogetherapp/core/localization/app_translations.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:mytogetherapp/core/theme/app_colors.dart";
import "package:phosphoricons_flutter/phosphoricons_flutter.dart";
import "package:cached_network_image/cached_network_image.dart";
import "package:auto_size_text/auto_size_text.dart";
import "package:share_plus/share_plus.dart";
import "package:url_launcher/url_launcher.dart";
import "../../presentation/widgets/image_skeleton_loader.dart";
import "../../../../core/presentation/widgets/full_screen_image_viewer.dart";
import "../../data/models/place_dto.dart";
import "package:mytogetherapp/features/wishlist/data/repositories/wishlist_repository.dart";
import "package:mytogetherapp/features/wishlist/presentation/screens/wishlist_page.dart";
import "../../../../core/presentation/widgets/app_dialog.dart";
import "package:mytogetherapp/core/auth/guest_auth_guard.dart";
import "../widgets/place_card.dart";
import "../../data/repositories/places_repository.dart";
import "../../share_links.dart";

class PlaceDetailPage extends StatefulWidget {
  final PlaceDto place;

  const PlaceDetailPage({
    super.key,
    required this.place,
  });

  @override
  State<PlaceDetailPage> createState() => _PlaceDetailPageState();
}

class _PlaceDetailPageState extends State<PlaceDetailPage>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  late AnimationController _zoomController;
  late AnimationController _entranceController;
  late Animation<double> _zoomAnimation;
  late Animation<double> _entranceOpacity;
  late Animation<Offset> _entranceSlide;
  bool _isScrolled = false;
  late bool _isFavorite;

  // Slideshow state
  late List<String> _allImages;
  int _currentImageIndex = 0;
  Timer? _slideshowTimer;

  List<PlaceDto> _otherPlaces = [];
  bool _isLoadingOtherPlaces = true;

  final WishlistRepository _wishlist = WishlistRepository.instance;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _isFavorite = _wishlist.isPrimed
        ? _wishlist.isPlaceSaved(widget.place.id)
        : widget.place.isFavorite;
    _wishlist.addListener(_onWishlistChanged);
    _primeFavoriteFromWishlist();

    final cover = widget.place.coverImage.isNotEmpty
        ? widget.place.coverImage
        : "";
    _allImages = [
      if (cover.isNotEmpty) cover,
      ...widget.place.galleryUrls,
    ];
    if (_allImages.isEmpty) {
      _allImages = [""];
    }

    // Ken Burns Animation Setup
    _zoomController = AnimationController(
      duration: const Duration(seconds: 20),
      vsync: this,
    );
    _zoomAnimation = Tween<double>(
      begin: 1.2,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _zoomController, curve: Curves.linear));
    _zoomController.repeat(reverse: true);

    // Entrance Animation Setup
    _entranceController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );
    _entranceOpacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Interval(0.2, 1.0, curve: Curves.easeOut),
      ),
    );
    _entranceSlide =
        Tween<Offset>(begin: const Offset(0, 0.05), end: Offset.zero).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Interval(0.2, 1.0, curve: Curves.easeOut),
      ),
    );
    _entranceController.forward();

    // Slideshow Timer
    _startSlideshow();
    _loadOtherPlaces();
  }

  void _loadOtherPlaces() {
    PlacesRepository.instance
        .fetchPlaces(
          page: 1,
          size: 8,
          latitude: widget.place.latitude,
          longitude: widget.place.longitude,
          random: true,
        )
        .then((feed) {
          if (mounted) {
            setState(() {
              _otherPlaces = feed.items
                  .where((p) => p.id != widget.place.id)
                  .toList();
              _isLoadingOtherPlaces = false;
            });
          }
        })
        .catchError((_) {
          if (mounted) {
            setState(() => _isLoadingOtherPlaces = false);
          }
        });
  }

  void _startSlideshow() {
    if (_allImages.length > 1) {
      _slideshowTimer = Timer.periodic(const Duration(seconds: 4), (timer) {
        if (mounted) {
          setState(() {
            _currentImageIndex = (_currentImageIndex + 1) % _allImages.length;
          });
        }
      });
    }
  }

  @override
  void dispose() {
    _wishlist.removeListener(_onWishlistChanged);
    _scrollController.dispose();
    _zoomController.dispose();
    _entranceController.dispose();
    _slideshowTimer?.cancel();
    super.dispose();
  }

  Future<void> _primeFavoriteFromWishlist() async {
    if (!_wishlist.isPrimed) {
      await _wishlist.loadAll();
    }
    if (!mounted) return;
    _onWishlistChanged();
  }

  void _onWishlistChanged() {
    if (!mounted || !_wishlist.isPrimed) return;
    final saved = _wishlist.isPlaceSaved(widget.place.id);
    if (saved != _isFavorite) {
      setState(() => _isFavorite = saved);
    }
  }

  Future<void> _toggleFavorite() async {
    if (!await GuestAuthGuard.requireAccount(context)) return;

    final next = !_isFavorite;
    setState(() => _isFavorite = next);
    try {
      await _wishlist.togglePlace(widget.place.id, next);
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr(next ? "wishlist.saved" : "wishlist.removed"),
          actionLabel: next ? context.tr("wishlist.view_action") : null,
          onAction: next
              ? () => WishlistPage.open(context,
                  initialTab: WishlistPage.tabPlaces)
              : null,
        );
      }
    } catch (_) {
      if (mounted) setState(() => _isFavorite = !next);
    }
  }

  void _onScroll() {
    if (_scrollController.hasClients) {
      final double offset = _scrollController.offset;
      if (offset > 200) {
        if (!_isScrolled) setState(() => _isScrolled = true);
      } else {
        if (_isScrolled) setState(() => _isScrolled = false);
      }
    }
  }

  Future<void> _callVenue() async {
    final phone = widget.place.phoneNumber?.replaceAll(RegExp(r"\s+"), "");
    if (phone == null || phone.isEmpty) return;
    final uri = Uri.parse("tel:$phone");
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else {
      if (mounted) AppDialog.showUnavailable(context);
    }
  }

  Future<void> _openWebsite() async {
    final url = widget.place.websiteUrl;
    if (url == null || url.isEmpty) return;
    final uri = Uri.parse(url.startsWith("http") ? url : "https://$url");
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      if (mounted) AppDialog.showUnavailable(context);
    }
  }

  Future<void> _openMap() async {
    final mapUrl = widget.place.googleMapsUrl;
    if (mapUrl != null && mapUrl.isNotEmpty) {
      final uri = Uri.parse(mapUrl);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return;
      }
    }
    final lat = widget.place.latitude;
    final lon = widget.place.longitude;
    if (lat != null && lon != null) {
      final uri =
          Uri.parse("https://www.google.com/maps/search/?api=1&query=$lat,$lon");
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return;
      }
    }
    if (mounted) AppDialog.showUnavailable(context);
  }

  Future<void> _sharePlace(BuildContext buttonContext) async {
    HapticFeedback.lightImpact();
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    final place = widget.place;
    final link = placeShareLink(placeId: place.id, title: place.titleEn);
    final text = context
        .tr('place.share_text')
        .replaceAll('{title}', place.displayTitle)
        .replaceAll(' {url}', '\n$link')
        .replaceAll('{url}', '\n$link');
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: place.displayTitle,
          sharePositionOrigin: origin,
        ),
      );
    } catch (_) {
      if (mounted) {
        AppDialog.showToast(
          context,
          context.tr('social.share_failed'),
          isError: true,
        );
      }
    }
  }

  static String _activityIcon(String key) {
    switch (key.toUpperCase()) {
      case "BADMINTON": return "🏸";
      case "SWIMMING": return "🏊";
      case "FOOTBALL": return "⚽";
      case "FUTSAL": return "🥅";
      case "GYM": return "🏋️";
      case "MUAY_THAI": return "🥊";
      case "TENNIS": return "🎾";
      case "ICE_SKATING": return "🧊";
      case "GAMES": return "🎳";
      case "ROOFTOP_VIEW": return "🏙️";
      case "SHOPPING": return "🛍️";
      case "NIGHT_MARKET": return "🏮";
      case "SIGHTSEEING": return "🗺️";
      case "PARK": return "🌳";
      case "KARAOKE": return "🎤";
      case "BOWLING": return "🎳";
      case "CINEMA": return "🎬";
      default: return "📍";
    }
  }

  static String _formatKey(String key) {
    return key
        .replaceAll("_", " ")
        .split(" ")
        .map((w) => w.isNotEmpty
            ? "${w[0].toUpperCase()}${w.substring(1).toLowerCase()}"
            : "")
        .join(" ");
  }

  static String _amenityIcon(String key) {
    switch (key.toUpperCase()) {
      case "FREE_WIFI":
      case "WIFI": return "📶";
      case "PARKING": return "🚗";
      case "LOCKER_ROOM":
      case "LOCKERS": return "🔒";
      case "SHOWER":
      case "SHOWERS": return "🚿";
      case "AIR_CONDITIONED":
      case "AC": return "❄️";
      case "EQUIPMENT_RENTAL": return "🏸";
      case "CAFE":
      case "RESTAURANT": return "☕";
      case "COACHING":
      case "TRAINER": return "👨‍🏫";
      case "TOWEL_SERVICE": return "🧖";
      case "SAUNA": return "🧖‍♂️";
      case "POOL_ACCESS": return "🏊";
      default: return "✨";
    }
  }

  Widget _buildContactActions(BuildContext context) {
    final hasPhone = widget.place.phoneNumber != null &&
        widget.place.phoneNumber!.isNotEmpty;
    final hasWeb = widget.place.websiteUrl != null &&
        widget.place.websiteUrl!.isNotEmpty;

    if (!hasPhone && !hasWeb) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0),
      child: Row(
        children: [
          if (hasPhone)
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _callVenue,
                icon: const Icon(
                  PhosphorIcons.phoneCallFill,
                  size: 16,
                  color: AppColors.primary,
                ),
                label: Text(
                  context.tr("place.btn_call"),
                  style: AppFonts.poppins(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: AppColors.primary, width: 1.2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          if (hasPhone && hasWeb) const SizedBox(width: 10),
          if (hasWeb)
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _openWebsite,
                icon: const Icon(
                  PhosphorIcons.globeSimpleBold,
                  size: 16,
                  color: Color(0xFF2563EB),
                ),
                label: Text(
                  context.tr("place.btn_website"),
                  style: AppFonts.poppins(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF2563EB),
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  side:
                      const BorderSide(color: Color(0xFF2563EB), width: 1.2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildActivitiesSection(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr("place.section_activities"),
            style: AppFonts.poppins(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF1D1D1F),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: widget.place.activities.map((act) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.25),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_activityIcon(act),
                        style: const TextStyle(fontSize: 14)),
                    const SizedBox(width: 6),
                    Text(
                      _formatKey(act),
                      style: AppFonts.poppins(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.primary,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildPricingPlansSection(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                context.tr("place.section_pricing"),
                style: AppFonts.poppins(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFF1D1D1F),
                ),
              ),
              const Spacer(),
              const Icon(PhosphorIcons.receiptBold,
                  size: 18, color: AppColors.primary),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: const Color(0xFFF9FAFB),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
            ),
            child: ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: widget.place.pricingPlans.length,
              separatorBuilder: (_, _) => Divider(
                color: Colors.grey.withValues(alpha: 0.15),
                height: 1,
                indent: 16,
                endIndent: 16,
              ),
              itemBuilder: (context, index) {
                final plan = widget.place.pricingPlans[index];
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    plan.title,
                                    style: AppFonts.poppins(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: const Color(0xFF1F2937),
                                    ),
                                  ),
                                ),
                                if (plan.isPopular) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFFEF3C7),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: const Color(0xFFF59E0B),
                                          width: 0.8),
                                    ),
                                    child: Text(
                                      context.tr("place.badge_popular"),
                                      style: AppFonts.poppins(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: const Color(0xFFB45309),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            plan.formattedPrice,
                            style: AppFonts.poppins(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primary,
                            ),
                          ),
                        ],
                      ),
                      if (plan.timeSlot != null &&
                          plan.timeSlot!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(PhosphorIcons.clock,
                                size: 12, color: Colors.grey[600]),
                            const SizedBox(width: 4),
                            Text(
                              plan.timeSlot!,
                              style: AppFonts.poppins(
                                fontSize: 12,
                                color: Colors.grey[600],
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (plan.note != null && plan.note!.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          plan.note!,
                          style: AppFonts.poppins(
                            fontSize: 11.5,
                            fontStyle: FontStyle.italic,
                            color: Colors.grey[500],
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAmenitiesSection(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr("place.section_amenities"),
            style: AppFonts.poppins(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: const Color(0xFF1D1D1F),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: widget.place.amenities.map((amenity) {
              return Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.grey[100],
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: Colors.grey.withValues(alpha: 0.2),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_amenityIcon(amenity),
                        style: const TextStyle(fontSize: 13)),
                    const SizedBox(width: 6),
                    Text(
                      _formatKey(amenity),
                      style: AppFonts.poppins(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: const Color(0xFF374151),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const double expandedHeight = 430.0;
    final double appBarHeight =
        kToolbarHeight + MediaQuery.of(context).padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: _isScrolled
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.white,
        body: Stack(
          children: [
            CustomScrollView(
              controller: _scrollController,
              physics: const BouncingScrollPhysics(),
              slivers: [
                // Animated Image Header
                SliverAppBar(
                  expandedHeight: expandedHeight,
                  pinned: true,
                  stretch: true,
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  automaticallyImplyLeading: false,
                  flexibleSpace: FlexibleSpaceBar(
                    stretchModes: const [StretchMode.zoomBackground],
                    background: Stack(
                      fit: StackFit.expand,
                      children: [
                        GestureDetector(
                          onTap: () {
                            Navigator.push(
                              context,
                              PageRouteBuilder(
                                opaque: false,
                                barrierDismissible: true,
                                pageBuilder: (context, _, _) =>
                                    FullScreenImageViewer(
                                  imageUrls: _allImages,
                                  initialIndex: _currentImageIndex,
                                  heroTagPrefix:
                                      "top_places_${widget.place.displayTitle}_",
                                ),
                              ),
                            );
                          },
                          child: ScaleTransition(
                            scale: _zoomAnimation,
                            child: Hero(
                              tag:
                                  "top_places_${widget.place.displayTitle}_${_allImages[_currentImageIndex]}",
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 1000),
                                layoutBuilder: (
                                  Widget? currentChild,
                                  List<Widget> previousChildren,
                                ) {
                                  return Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      ...previousChildren,
                                      ?currentChild,
                                    ],
                                  );
                                },
                                transitionBuilder:
                                    (Widget child, Animation<double> animation) {
                                  return FadeTransition(
                                    opacity: animation,
                                    child: child,
                                  );
                                },
                                child: CachedNetworkImage(memCacheWidth: 1080, 
                                  fadeInDuration: Duration.zero,
                                  fadeOutDuration: Duration.zero,
                                  key: ValueKey(_allImages[_currentImageIndex]),
                                  imageUrl: _allImages[_currentImageIndex],
                                  fit: BoxFit.cover,
                                  width: double.infinity,
                                  height: double.infinity,
                                  placeholder: (context, url) => const Center(
                                    child: CircularProgressIndicator(
                                      color: Colors.white,
                                    ),
                                  ),
                                  errorWidget: (context, url, error) =>
                                      const Icon(
                                    Icons.error,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Top Shadow for readability
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 120,
                          child: IgnorePointer(
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.black.withValues(alpha: 0.4),
                                    Colors.black.withValues(alpha: 0.0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Content Section
                SliverToBoxAdapter(
                  child: SlideTransition(
                    position: _entranceSlide,
                    child: FadeTransition(
                      opacity: _entranceOpacity,
                      child: Container(
                        color: Colors.white,
                        child: Stack(
                          children: [
                            Container(
                              margin: const EdgeInsets.only(top: 60),
                              padding: const EdgeInsets.only(
                                top: 40,
                                bottom: 120,
                              ),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.vertical(
                                  top: Radius.circular(35),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Description
                                  if (widget.place.displayDescription.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 20.0,
                                      ),
                                      child: Text(
                                        widget.place.displayDescription,
                                        style: AppFonts.poppins(
                                          fontSize: 15,
                                          color: Colors.grey[600],
                                          height: 1.6,
                                        ),
                                      ),
                                    ),

                                  // Quick Contact / Actions
                                  _buildContactActions(context),

                                  // Activities
                                  if (widget.place.activities.isNotEmpty) ...[
                                    const SizedBox(height: 28),
                                    _buildActivitiesSection(context),
                                  ],

                                  // Pricing Plans
                                  if (widget.place.pricingPlans.isNotEmpty) ...[
                                    const SizedBox(height: 28),
                                    _buildPricingPlansSection(context),
                                  ],

                                  // Amenities
                                  if (widget.place.amenities.isNotEmpty) ...[
                                    const SizedBox(height: 28),
                                    _buildAmenitiesSection(context),
                                  ],

                                  // Photo Gallery
                                  if (widget.place.galleryUrls.isNotEmpty) ...[
                                    const SizedBox(height: 32),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 20.0,
                                      ),
                                      child: Text(
                                        context.tr("place.photo_gallery"),
                                        style: AppFonts.poppins(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.black,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 16),
                                    SizedBox(
                                      height: 200,
                                      child: ListView.builder(
                                        padding: const EdgeInsets.only(
                                          left: 20.0,
                                        ),
                                        scrollDirection: Axis.horizontal,
                                        itemCount:
                                            widget.place.galleryUrls.length,
                                        itemBuilder: (context, index) {
                                          return GestureDetector(
                                            onTap: () {
                                              Navigator.push(
                                                context,
                                                PageRouteBuilder(
                                                  opaque: false,
                                                  barrierDismissible: true,
                                                  pageBuilder: (context, _, _) =>
                                                      FullScreenImageViewer(
                                                    imageUrls:
                                                        widget.place.galleryUrls,
                                                    initialIndex: index,
                                                    heroTagPrefix:
                                                        "gallery_${widget.place.displayTitle}_",
                                                  ),
                                                ),
                                              );
                                            },
                                            child: Container(
                                              width: 150,
                                              margin: const EdgeInsets.only(
                                                right: 16,
                                              ),
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(20),
                                              ),
                                              child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(20),
                                                child: Hero(
                                                  tag:
                                                      "gallery_${widget.place.displayTitle}_${widget.place.galleryUrls[index]}",
                                                  child: CachedNetworkImage(
                                                    fadeInDuration: Duration.zero,
                                                    fadeOutDuration:
                                                        Duration.zero,
                                                    imageUrl: widget.place
                                                        .galleryUrls[index],
                                                    fit: BoxFit.cover,
                                                    placeholder:
                                                        (context, url) =>
                                                            const ImageSkeletonLoader(
                                                      height: 200,
                                                      width: 150,
                                                    ),
                                                    errorWidget: (
                                                      context,
                                                      url,
                                                      error,
                                                    ) => Container(
                                                      color: Colors.grey[200],
                                                      child: const Icon(
                                                        Icons.error,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],

                                  // Other Places to Explore
                                  _buildOtherPlacesSection(context),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),

            // Floating Title and View on Map Section
            AnimatedBuilder(
              animation: _scrollController,
              builder: (context, child) {
                double scrollOffset = 0.0;
                if (_scrollController.hasClients) {
                  scrollOffset = _scrollController.offset;
                }

                // Calculate position: start at bottom of image, move up with scroll
                const double initialTop = expandedHeight - 50;
                double currentTop = initialTop - scrollOffset;

                // Fade out as it reaches the top
                double opacity = 1.0;
                if (scrollOffset > 150) {
                  opacity = (1.0 - (scrollOffset - 150) / 100).clamp(0.0, 1.0);
                }

                return Stack(
                  children: [
                    // Bottom Fade synchronized with scroll
                    Positioned(
                      top: expandedHeight - 90 - scrollOffset,
                      left: 0,
                      right: 0,
                      height: 140,
                      child: IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.white.withValues(alpha: 0.0),
                                Colors.white.withValues(alpha: 0.6),
                                Colors.white.withValues(alpha: 0.9),
                                Colors.white.withValues(alpha: 0.95),
                                Colors.white,
                                Colors.white,
                              ],
                              stops: const [0.0, 0.2, 0.4, 0.6, 0.8, 1.0],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Floating Title Section
                    Positioned(
                      top: currentTop,
                      left: 20,
                      right: 20,
                      child: Opacity(
                        opacity: opacity,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            AutoSizeText(
                              widget.place.displayTitle,
                              maxLines: 2,
                              minFontSize: 16,
                              style: AppFonts.poppins(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF1D1D1F),
                                height: 1.1,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                const Icon(
                                  PhosphorIcons.mapPinFill,
                                  color: AppColors.primary,
                                  size: 14,
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    widget.place.locationName,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppFonts.poppins(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: const Color(
                                        0xFF1D1D1F,
                                      ).withValues(alpha: 0.7),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (widget.place.formattedHours.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Icon(
                                    PhosphorIcons.clock,
                                    color: Colors.green[600],
                                    size: 14,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    widget.place.formattedHours,
                                    style: AppFonts.poppins(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.green[600],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),

            // Custom Floating App Bar (Back/Heart)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                padding: EdgeInsets.only(
                  top: MediaQuery.of(context).padding.top,
                ),
                height: appBarHeight,
                decoration: BoxDecoration(
                  color: _isScrolled ? Colors.white : Colors.transparent,
                  border: Border(
                    bottom: BorderSide(
                      color: _isScrolled
                          ? Colors.black.withValues(alpha: 0.05)
                          : Colors.transparent,
                      width: 1,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 16),
                    _buildCircleIconButton(
                      icon: PhosphorIcons.arrowLeft,
                      onPressed: () => Navigator.pop(context),
                      isScrolled: _isScrolled,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 300),
                        opacity: _isScrolled ? 1.0 : 0.0,
                        child: AutoSizeText(
                          widget.place.displayTitle,
                          maxLines: 1,
                          minFontSize: 14,
                          style: AppFonts.poppins(
                            color: Colors.black,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    const Spacer(),
                    _buildCircleIconButton(
                      icon: _isFavorite
                          ? PhosphorIcons.heartFill
                          : PhosphorIcons.heart,
                      onPressed: _toggleFavorite,
                      isScrolled: _isScrolled,
                      iconColorOverride: _isFavorite ? AppColors.primary : null,
                    ),
                    const SizedBox(width: 16),
                  ],
                ),
              ),
            ),

            // Fixed Bottom Action Bar (Share + Google Maps)
            Positioned(
              bottom: MediaQuery.of(context).padding.bottom > 0
                  ? MediaQuery.of(context).padding.bottom + 10
                  : 20,
              left: 20,
              right: 20,
              child: Row(
                children: [
                  // Share Button
                  Container(
                    height: 50,
                    width: 50,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 10,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Builder(
                      builder: (buttonContext) => IconButton(
                        icon: const Icon(
                          PhosphorIcons.shareNetworkFill,
                          color: Colors.black87,
                          size: 22,
                        ),
                        onPressed: () => _sharePlace(buttonContext),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  // View on Google Maps Button
                  Expanded(
                    child: GestureDetector(
                      onTap: _openMap,
                      child: Container(
                        height: 50,
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        decoration: BoxDecoration(
                          gradient: AppColors.primaryGradient,
                          borderRadius: BorderRadius.circular(25),
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.35),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              PhosphorIcons.mapTrifoldFill,
                              color: Colors.white,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              context.tr("place.view_on_map"),
                              style: AppFonts.poppins(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ],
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
    );
  }

  Widget _buildCircleIconButton({
    required IconData icon,
    required VoidCallback onPressed,
    required bool isScrolled,
    Color? iconColorOverride,
  }) {
    final Color iconColor =
        iconColorOverride ?? (isScrolled ? Colors.black : Colors.white);
    final Color backgroundColor = isScrolled
        ? Colors.transparent
        : Colors.black.withValues(alpha: 0.3);

    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: backgroundColor, shape: BoxShape.circle),
      child: IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        icon: Icon(icon, color: iconColor, size: 24),
        onPressed: onPressed,
      ),
    );
  }

  Widget _buildOtherPlacesSection(BuildContext context) {
    if (!_isLoadingOtherPlaces && _otherPlaces.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 32),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20.0),
          child: Text(
            context.tr("place.other_places"),
            style: AppFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.w700,
              color: Colors.black,
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (_isLoadingOtherPlaces)
          const SizedBox(
            height: 250,
            child: Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          )
        else
          SizedBox(
            height: 250,
            child: ListView.builder(
              padding: const EdgeInsets.only(left: 20.0),
              physics: const BouncingScrollPhysics(),
              scrollDirection: Axis.horizontal,
              itemCount: _otherPlaces.length,
              itemBuilder: (context, index) {
                final place = _otherPlaces[index];
                final image = place.coverImage.isNotEmpty
                    ? place.coverImage
                    : (place.galleryUrls.isNotEmpty
                        ? place.galleryUrls.first
                        : "");
                return Padding(
                  padding: const EdgeInsets.only(right: 14.0),
                  child: SizedBox(
                    width: 190,
                    height: 250,
                    child: PlaceCard(
                      name: place.displayTitle,
                      category: place.locationName,
                      distance: place.formattedDistance,
                      imagePath: image,
                      primaryActivity: place.primaryActivity,
                      startingPrice: place.startingPrice,
                      placeId: place.id,
                      isFavorite: _wishlist.isPrimed
                          ? _wishlist.isPlaceSaved(place.id)
                          : place.isFavorite,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => PlaceDetailPage(place: place),
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

}
