import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:phosphoricons_flutter/phosphoricons_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:pretty_qr_code/pretty_qr_code.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/utils/price_formatter.dart';
import '../../../../core/utils/file_url_util.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/network/websocket_service.dart';
import '../../../../core/media/picked_image.dart';
import '../../../../core/media/image_bytes_saver.dart';
import '../../../../core/media/image_crop_helper.dart';
import '../../../../core/presentation/widgets/custom_loading_indicator.dart';
import '../../../../core/presentation/widgets/primary_gradient_button.dart';
import '../../../../core/presentation/widgets/app_dialog.dart';
import '../../../reviews/presentation/widgets/image_upload_bottom_sheet.dart';
import '../../../../core/localization/locale_controller.dart';
import '../../data/active_order_state.dart';
import 'omise_payment_section.dart';

/// Grab-style Payment Bottom Sheet Modal
/// Displays PromptPay QR / TrueMoney for orders >= ฿20
/// and automatically switches to Bank Slip upload for orders < ฿20 (Option 2)
/// or upon manual request.
class OrderPaymentBottomSheet extends StatefulWidget {
  final ActiveOrderItem order;
  final int orderId;
  final double foodTotal;
  final double deliveryFee;
  final VoidCallback onPaymentCompleted;

  const OrderPaymentBottomSheet({
    super.key,
    required this.order,
    required this.orderId,
    required this.foodTotal,
    required this.deliveryFee,
    required this.onPaymentCompleted,
  });

  static Future<bool?> show(
    BuildContext context, {
    required ActiveOrderItem order,
    required int orderId,
    required double foodTotal,
    required double deliveryFee,
    required VoidCallback onPaymentCompleted,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      enableDrag: true,
      isDismissible: true,
      builder: (ctx) => OrderPaymentBottomSheet(
        order: order,
        orderId: orderId,
        foodTotal: foodTotal,
        deliveryFee: deliveryFee,
        onPaymentCompleted: onPaymentCompleted,
      ),
    );
  }

  @override
  State<OrderPaymentBottomSheet> createState() =>
      _OrderPaymentBottomSheetState();
}

class _OrderPaymentBottomSheetState extends State<OrderPaymentBottomSheet> {
  bool _forceSlip = false;
  PickedImage? _receiptImage;
  bool _isUploadingSlip = false;
  bool _isLoadingBankDetails = false;
  bool _paymentSucceeded = false;
  StreamSubscription? _orderSub;

  final ImagePicker _imagePicker = ImagePicker();
  final GlobalKey _companyQrKey = GlobalKey();
  bool _isSavingQr = false;
  String? _companyBankName;
  String? _companyQrPayload;
  String? _companyQrImageUrl;
  double? _expectedPayAmount;
  double _satangDiscount = 0.0;
  DateTime? _paymentExpiresAt;
  bool _bridgeOnline = false;
  bool _showFallbackSlipSection = false;
  Timer? _pollTimer;
  Timer? _countdownTimer;
  bool _isPollingOrder = false;

  double get _originalTotal {
    final stateTotal = widget.order.totalAmount;
    if (stateTotal != null && stateTotal > 0) return stateTotal;
    final food = widget.order.itemPrice ?? widget.foodTotal;
    final fee = widget.order.deliveryFee ?? widget.deliveryFee;
    return food + fee;
  }

  double get _payableTotal {
    if (_isCompanySlip && _expectedPayAmount != null && _expectedPayAmount! > 0) {
      return _expectedPayAmount!;
    }
    return _originalTotal;
  }

  bool get _isUnderMinimum => _originalTotal > 0 && _originalTotal < 20.0;

  @override
  void initState() {
    super.initState();
    _companyQrPayload = widget.order.companyQrPayload;
    _companyQrImageUrl = widget.order.shopPaymentQrUrl;
    _expectedPayAmount = widget.order.expectedPayAmount;
    _satangDiscount = widget.order.satangDiscount ?? 0.0;
    _paymentExpiresAt = widget.order.paymentExpiresAt;
    _bridgeOnline = widget.order.bridgeOnline;
    // Only use Omise when the order's channel is explicitly OMISE and >= ฿20.
    // COMPANY_SLIP (K BIZ Zero-Screenshot + EasySlip fallback) and unverified SLIP orders use the Bank QR view.
    if (!_isOmiseActive || _isUnderMinimum || widget.order.isSlipRequested) {
      _forceSlip = true;
    }
    _fetchBankDetailsIfNeeded();
    if (_isCompanySlip) {
      _startAutoVerifyTimers();
    }

    // Listen to WebSocket order updates while modal is open
    _orderSub = WebSocketService().orderUpdates.listen((update) {
      if (!mounted) return;
      final state = ActiveOrderState.instance;
      if (state.orderStatus >= 2 ||
          ActiveOrderState.isCookingTransitionStatus(state.backendStatus ?? '')) {
        _triggerSuccessCelebration();
      }
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _orderSub?.cancel();
    super.dispose();
  }

  void _startAutoVerifyTimers() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _paymentSucceeded) return;
      setState(() {});
    });

    // Poll backend every 3 seconds with cache bypass so returning from K PLUS / SCB
    // immediately detects PAID -> COOKING even if WebSocket paused in background.
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pollOrderPaidStatus();
    });
  }

  Future<void> _pollOrderPaidStatus() async {
    if (!mounted || _paymentSucceeded || _isPollingOrder) return;
    _isPollingOrder = true;
    try {
      final res = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/orders/${widget.orderId}',
        options: const CacheOptions(
          store: null,
          policy: CachePolicy.refresh,
        ).toOptions(),
      );
      if (!mounted || _paymentSucceeded) return;
      final data = res.data;
      final inner = (data is Map ? data['data'] : null) ?? data;
      if (inner is Map) {
        final rawStatus = (inner['status'] ?? inner['orderStatus'])
            ?.toString()
            .toUpperCase();
        if (rawStatus == 'COOKING' ||
            rawStatus == 'PAYMENT_VERIFIED' ||
            rawStatus == 'READY_FOR_PICKUP' ||
            rawStatus == 'ON_THE_WAY' ||
            rawStatus == 'DELIVERED' ||
            rawStatus == 'PICKED_UP') {
          final order = ActiveOrderState.instance.getOrder(widget.order.orderId);
          if (order != null) {
            order.backendStatus = rawStatus;
            order.orderStatus = 2;
            order.isPaymentChecking = false;
            ActiveOrderState.instance.setOrderStatus(2, orderId: order.orderId);
          }
          _triggerSuccessCelebration();
        }
      }
    } catch (_) {
      // Transient polling error — next 3s tick will retry silently.
    } finally {
      _isPollingOrder = false;
    }
  }

  String _formatRemainingCountdown() {
    final exp = _paymentExpiresAt;
    if (exp == null) return '';
    final diff = exp.difference(DateTime.now());
    if (diff.isNegative) return '00:00';
    final mins = diff.inMinutes.toString().padLeft(2, '0');
    final secs = (diff.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String? _extractQrPayload(Map map) {
    final nested = map['companyPayment'] is Map ? map['companyPayment'] as Map : null;
    final raw = map['qrPayload'] ??
        map['qr_payload'] ??
        map['companyQrPayload'] ??
        map['company_qr_payload'] ??
        map['promptpayPayload'] ??
        map['promptpay_payload'] ??
        map['qrData'] ??
        map['qrString'] ??
        map['qrCode'] ??
        map['payload'] ??
        (nested != null
            ? (nested['qrPayload'] ??
                nested['qr_payload'] ??
                nested['companyQrPayload'] ??
                nested['promptpayPayload'] ??
                nested['payload'])
            : null);
    final str = raw?.toString().trim();
    if (str == null || str.isEmpty || str == 'null') return null;
    return str;
  }

  String? _extractQrImageUrl(Map map) {
    final nested = map['companyPayment'] is Map ? map['companyPayment'] as Map : null;
    final raw = map['qrImageUrl'] ??
        map['qr_image_url'] ??
        map['qrUrl'] ??
        map['qr_url'] ??
        map['qr'] ??
        (nested != null
            ? (nested['qrImageUrl'] ??
                nested['qr_image_url'] ??
                nested['qrUrl'] ??
                nested['qr'])
            : null);
    final str = raw?.toString().trim();
    if (str == null || str.isEmpty || str == 'null') return null;
    return FileUrlUtil.resolve(str);
  }

  Future<void> _fetchBankDetailsIfNeeded() async {
    final noCacheOptions = const CacheOptions(
      store: null,
      policy: CachePolicy.refresh,
    ).toOptions();

    if (_isCompanySlip) {
      if (mounted) setState(() => _isLoadingBankDetails = true);
      bool gotCompanyQr = false;
      try {
        final response = await ApiClient().dio.get(
          '${ApiClient.apiPrefix}/user/orders/${widget.orderId}/pay/company-qr',
          options: noCacheOptions,
        );
        if (!mounted) return;
        if (kDebugMode) {
          debugPrint(
            'OrderPaymentBottomSheet: /pay/company-qr (${widget.orderId}) => ${response.statusCode} ${response.data}',
          );
        }
        if (response.statusCode == 200 && response.data != null) {
          final data = response.data;
          final inner = (data is Map ? data['data'] : null) ?? data;
          if (inner is Map) {
            final accNumber = (inner['accountNumber'] ?? inner['account_number'])?.toString();
            final accName = (inner['accountName'] ?? inner['account_name'])?.toString();
            final bankName = (inner['bankName'] ?? inner['bank_name'])?.toString();
            final resolvedQrUrl = _extractQrImageUrl(inner);
            final companyQrPayload = _extractQrPayload(inner);
            final expectedAmt = double.tryParse(
              (inner['amount'] ?? inner['expectedPayAmount'])?.toString() ?? '',
            );
            final satangDisc = double.tryParse(
              (inner['satangDiscount'] ?? inner['satang_discount'])?.toString() ?? '',
            );
            final expiresAtRaw =
                (inner['expiresAt'] ?? inner['paymentExpiresAt'])?.toString();
            final parsedExpiresAt =
                expiresAtRaw != null ? DateTime.tryParse(expiresAtRaw) : null;
            final isBridgeOnline = inner['bridgeOnline'] == true ||
                inner['autoVerifyMode']?.toString().toUpperCase() == 'BANK_NOTI';
            _companyBankName = bankName;
            if (expectedAmt != null && expectedAmt > 0) {
              _expectedPayAmount = expectedAmt;
            }
            if (satangDisc != null && satangDisc >= 0) {
              _satangDiscount = satangDisc;
            }
            if (parsedExpiresAt != null) {
              _paymentExpiresAt = parsedExpiresAt;
            }
            _bridgeOnline = isBridgeOnline;
            if (companyQrPayload != null && companyQrPayload.isNotEmpty) {
              _companyQrPayload = companyQrPayload;
              gotCompanyQr = true;
            }
            if (resolvedQrUrl != null && resolvedQrUrl.isNotEmpty) {
              _companyQrImageUrl = resolvedQrUrl;
              gotCompanyQr = true;
            } else {
              _companyQrImageUrl = null;
            }
            // Clear any stale shop QR/icon before storing MyTogether's official KBiz info.
            final target = ActiveOrderState.instance.getOrder(widget.order.orderId);
            if (target != null && (resolvedQrUrl == null || resolvedQrUrl.isEmpty)) {
              target.shopPaymentQrUrl = null;
            }
            ActiveOrderState.instance.updatePaymentMethodDetails(
              accountNumber: accNumber,
              accountName: accName,
              qrUrl: resolvedQrUrl,
              companyQrPayload: companyQrPayload,
              expectedPayAmount: expectedAmt,
              satangDiscount: satangDisc,
              paymentExpiresAt: parsedExpiresAt,
              bridgeOnline: isBridgeOnline,
              orderId: widget.order.orderId,
            );
          }
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            'OrderPaymentBottomSheet: /pay/company-qr failed for order ${widget.orderId}: $e',
          );
        }
      }
      if (gotCompanyQr) {
        if (mounted) setState(() => _isLoadingBankDetails = false);
        return;
      }
      // Fall through to GET /user/orders/:id below if company-qr failed or lacked QR data.
    }

    final liveOrder =
        ActiveOrderState.instance.getOrder(widget.order.orderId) ?? widget.order;
    if (!_isCompanySlip &&
        liveOrder.paymentAccountNumber != null &&
        liveOrder.paymentAccountNumber!.trim().isNotEmpty &&
        liveOrder.shopPaymentQrUrl != null &&
        liveOrder.shopPaymentQrUrl!.trim().isNotEmpty) {
      return;
    }

    if (mounted) setState(() => _isLoadingBankDetails = true);
    try {
      final response = await ApiClient().dio.get(
        '${ApiClient.apiPrefix}/user/orders/${widget.orderId}',
        options: noCacheOptions,
      );
      if (!mounted) return;
      if (response.statusCode == 200 && response.data != null) {
        final data = response.data;
        final inner = (data is Map ? data['data'] : null) ?? data;
        Map<String, dynamic> paymentMethod = {};
        if (inner is Map && inner['paymentMethod'] is Map) {
          paymentMethod = Map<String, dynamic>.from(inner['paymentMethod'] as Map);
        } else if (inner is Map) {
          paymentMethod = Map<String, dynamic>.from(inner);
        }
        final accNumber = (paymentMethod['accountNumber'] ??
                paymentMethod['account'])
            ?.toString();
        final accName = (paymentMethod['accountName'] ??
                paymentMethod['name'] ??
                paymentMethod['accountHolderName'])
            ?.toString();
        final resolvedQrUrl = _extractQrImageUrl(paymentMethod) ??
            (inner is Map ? _extractQrImageUrl(inner) : null);
        final iconUrl = (paymentMethod['iconUrl'] ?? paymentMethod['image'])
            ?.toString();
        final companyQrPayload =
            (inner is Map ? _extractQrPayload(inner) : null) ??
                _extractQrPayload(paymentMethod);

        if (companyQrPayload != null && companyQrPayload.isNotEmpty) {
          _companyQrPayload = companyQrPayload;
        }
        if (resolvedQrUrl != null && resolvedQrUrl.isNotEmpty) {
          _companyQrImageUrl = resolvedQrUrl;
        }

        ActiveOrderState.instance.updatePaymentMethodDetails(
          accountNumber: accNumber,
          accountName: accName,
          qrUrl: resolvedQrUrl,
          companyQrPayload: companyQrPayload,
          imageUrl: iconUrl != null && iconUrl.isNotEmpty ? FileUrlUtil.resolve(iconUrl) : null,
          orderId: widget.order.orderId,
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          'OrderPaymentBottomSheet: /orders/${widget.orderId} fallback failed: $e',
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingBankDetails = false);
    }
  }

  void _triggerSuccessCelebration() {
    if (_paymentSucceeded || !mounted) return;
    setState(() => _paymentSucceeded = true);
    HapticFeedback.heavyImpact();
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (!mounted) return;
      widget.onPaymentCompleted();
      Navigator.of(context).pop(true);
    });
  }

  Future<void> _pickReceiptImage() async {
    if (_isUploadingSlip) return;
    final action = await ImageUploadBottomSheet.show(
      context,
      showRemove: _receiptImage != null,
    );
    if (action == null || !mounted) return;

    if (action == ImageUploadAction.remove) {
      setState(() => _receiptImage = null);
      return;
    }

    final source = action == ImageUploadAction.camera
        ? ImageSource.camera
        : ImageSource.gallery;

    try {
      final picked = await _imagePicker.pickImage(
        source: source,
        imageQuality: 85,
        maxWidth: 2048,
      );
      if (picked == null || !mounted) return;

      // For COMPANY_SLIP EasySlip fallback: skip cropping (keeps Bank of Thailand Mini-QR intact)
      // and auto-submit immediately so fallback takes 1 tap instead of 4.
      final XFile finalFile;
      if (_isCompanySlip) {
        finalFile = picked;
      } else {
        final cropped = await ImageCropHelper.crop(picked);
        if (cropped == null || !mounted) return;
        finalFile = cropped;
      }

      final image = await PickedImage.fromXFile(finalFile);
      if (!mounted) return;
      setState(() => _receiptImage = image);
      if (_isCompanySlip) {
        await _submitSlip();
      }
    } catch (e) {
      if (!mounted) return;
      AppDialog.showToast(context, 'Failed to pick image: $e', isError: true);
    }
  }

  Future<void> _submitSlip() async {
    if (_receiptImage == null || _isUploadingSlip) return;
    setState(() => _isUploadingSlip = true);

    try {
      final formData = FormData.fromMap({
        'paymentImage': _receiptImage!.toMultipartFile(),
      });

      final res = await ApiClient().dio.patch(
        '${ApiClient.apiPrefix}/user/orders/${widget.orderId}/payment',
        data: formData,
      );

      if (!mounted) return;
      final bool autoVerified =
          res.data is Map && res.data['autoVerified'] == true;
      final order = ActiveOrderState.instance.getOrder(widget.order.orderId);

      if (autoVerified) {
        if (order != null) {
          order.backendStatus = 'COOKING';
          order.orderStatus = 2;
          order.isPaymentChecking = false;
          ActiveOrderState.instance.setOrderStatus(2, orderId: order.orderId);
        }
        _triggerSuccessCelebration();
        return;
      }

      AppDialog.showToast(
        context,
        _t(
          en: 'Slip uploaded! Shop is verifying.',
          mm: 'စလစ်တင်ပြီးပါပြီ။ ဆိုင်မှ စစ်ဆေးနေပါသည်',
          th: 'ส่งสลิปแล้ว! ร้านค้ากำลังตรวจสอบ',
        ),
      );
      if (order != null) {
        order.isPaymentChecking = true;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      String errorMsg = _t(
        en: 'Failed to upload payment slip',
        mm: 'ငွေလွှဲစလစ် တင်ခြင်း မအောင်မြင်ပါ',
        th: 'ไม่สามารถอัปโหลดสลิปได้',
      );
      if (e is DioException) {
        errorMsg = e.response?.data?['message']?.toString() ?? errorMsg;
      }
      AppDialog.showToast(context, errorMsg, isError: true);
    } finally {
      if (mounted) setState(() => _isUploadingSlip = false);
    }
  }

  String _t({required String en, required String mm, required String th}) {
    return LocaleController.instance.localized(en: en, mm: mm, th: th);
  }

  bool get _isOmiseActive {
    return widget.order.isOmisePayment;
  }

  bool get _isCompanySlip => widget.order.isCompanySlipPayment;

  @override
  Widget build(BuildContext context) {
    final double maxSheetHeight = MediaQuery.of(context).size.height * 0.90;

    return ListenableBuilder(
      listenable: Listenable.merge([
        LocaleController.instance,
        ActiveOrderState.instance,
      ]),
      builder: (context, _) {
        return Container(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          decoration: const BoxDecoration(
            color: Color(0xFFF8FAFC),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            boxShadow: [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 20,
                offset: Offset(0, -4),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Grab drag handle
                _buildTopBar(),

                // Success celebration overlay or main content
                if (_paymentSucceeded)
                  _buildSuccessState()
                else
                  Flexible(
                    child: (_forceSlip || !_isOmiseActive)
                        ? _buildManualSlipView()
                        : OmisePaymentSection(
                            order: widget.order,
                            orderId: widget.orderId,
                            initialMethod:
                                widget.order.preferredOmiseMethod ?? 'PROMPTPAY',
                            onPaymentCompleted: _triggerSuccessCelebration,
                            onFallbackToSlip: () {
                              setState(() => _forceSlip = true);
                            },
                          ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopBar() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Center(
        child: Container(
          width: 38,
          height: 4,
          decoration: BoxDecoration(
            color: const Color(0xFFCBD5E1),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }

  Widget _buildSuccessState() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
              color: Color(0xFFECFDF5),
              shape: BoxShape.circle,
            ),
            child: const Center(
              child: Icon(
                PhosphorIconsFill.checkCircle,
                color: Color(0xFF10B981),
                size: 48,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            _t(
              en: 'Payment Successful!',
              mm: 'ငွေပေးချေမှု အောင်မြင်ပါသည်!',
              th: 'ชำระเงินสำเร็จ!',
            ),
            style: GoogleFonts.poppins(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF0F172A),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _t(
              en: 'Payment Confirmed • Shop is preparing your order',
              mm: 'ငွေပေးချေမှု အတည်ပြုပြီးပါပြီ • ဆိုင်မှ စတင်ချက်ပြုတ်နေပါပြီ',
              th: 'ยืนยันการชำระเงินแล้ว • ร้านค้ากำลังเตรียมอาหาร',
            ),
            textAlign: TextAlign.center,
            style: GoogleFonts.poppins(
              fontSize: 12.5,
              color: const Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _saveCompanyQrToGallery() async {
    if (_isSavingQr) return;
    setState(() => _isSavingQr = true);
    try {
      final boundary =
          _companyQrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      await saveImageBytes(
        byteData.buffer.asUint8List(),
        name: 'mytogether_qr_${widget.orderId}',
      );
      if (!mounted) return;
      AppDialog.showToast(
        context,
        _t(
          en: 'QR code saved to gallery!',
          mm: 'QR ကို Gallery ထဲ သိမ်းပြီးပါပြီ!',
          th: 'บันทึก QR โค้ดลงแกลเลอรีแล้ว!',
        ),
      );
    } catch (_) {
      // Ignored
    } finally {
      if (mounted) setState(() => _isSavingQr = false);
    }
  }

  Widget _buildManualSlipView() {
    final order =
        ActiveOrderState.instance.getOrder(widget.order.orderId) ?? widget.order;
    final accNumber = order.paymentAccountNumber;
    final accName = order.paymentAccountName;
    final dynamicQrPayload =
        (_companyQrPayload ?? order.companyQrPayload)?.trim();
    final qrUrl = _isCompanySlip
        ? (_companyQrImageUrl ?? order.shopPaymentQrUrl)
        : (_companyQrImageUrl ??
            order.shopPaymentQrUrl ??
            order.paymentMethodImageUrl);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Total Amount banner
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _t(
                          en: 'EXACT AMOUNT TO PAY',
                          mm: 'ပေးချေရမည့် အတိအကျငွေပမာဏ',
                          th: 'ยอดโอนที่ต้องชำระ (กรุณาโอนตามยอดนี้)',
                        ),
                        style: GoogleFonts.poppins(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF64748B),
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          ShaderMask(
                            shaderCallback: (bounds) =>
                                AppColors.primaryGradient.createShader(
                              Rect.fromLTWH(0, 0, bounds.width, bounds.height),
                            ),
                            child: Text(
                              _payableTotal.toFormattedPrice(),
                              style: GoogleFonts.poppins(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          if (_isCompanySlip && _satangDiscount > 0) ...[
                            Text(
                              _originalTotal.toFormattedPrice(),
                              style: GoogleFonts.poppins(
                                fontSize: 13,
                                color: const Color(0xFF94A3B8),
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFDCFCE7),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '-฿${_satangDiscount.toStringAsFixed(2)}',
                                style: GoogleFonts.poppins(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: const Color(0xFF15803D),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
                if (_isCompanySlip && _paymentExpiresAt != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF7ED),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFED7AA)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          PhosphorIconsBold.clock,
                          size: 13,
                          color: Color(0xFFEA580C),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          _formatRemainingCountdown(),
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: const Color(0xFFEA580C),
                          ),
                        ),
                      ],
                    ),
                  )
                else if (!_isUnderMinimum && _isOmiseActive)
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _forceSlip = false),
                    icon: const Icon(PhosphorIconsBold.qrCode, size: 14),
                    label: Text(
                      _t(
                        en: 'Use PromptPay',
                        mm: 'PromptPay သုံးမည်',
                        th: 'ใช้ PromptPay',
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.primary,
                      side: BorderSide(color: AppColors.primary),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      textStyle: GoogleFonts.poppins(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Under ฿20 Warning notice (only applies to Omise gateway)
          if (_isUnderMinimum && _isOmiseActive) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    PhosphorIconsFill.info,
                    color: Color(0xFFD97706),
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _t(
                        en: 'Order total (${_payableTotal.toFormattedPrice()}) is under ฿20. PromptPay cannot be processed directly. Please transfer to the bank account and upload the slip.\n(Omise requires minimum ฿20 for online payment)',
                        mm: 'ငွေပေးချေမှုပမာဏ (${_payableTotal.toFormattedPrice()}) သည် ฿20 အောက်ဖြစ်ပါသဖြင့် PromptPay တိုက်ရိုက်ပေးချေမှု မရနိုင်ပါ။ ဘဏ်အကောင့်သို့ လွှဲပြောင်းပြီး စလစ်တင်၍ ပေးချေပေးပါရန်။\n(အွန်လိုင်းငွေပေးချေမှုအတွက် အနည်းဆုံး ฿20 လိုအပ်ပါသည်)',
                        th: 'ยอดชำระ (${_payableTotal.toFormattedPrice()}) ต่ำกว่า ฿20 ไม่สามารถใช้ PromptPay ได้โดยตรง กรุณาโอนเงินเข้าบัญชีธนาคารและแนบสลิป\n(การชำระเงินออนไลน์ต้องมียอดขั้นต่ำ ฿20)',
                      ),
                      style: GoogleFonts.poppins(
                        fontSize: 11.5,
                        color: const Color(0xFF92400E),
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Bank Details Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(PhosphorIconsBold.bank,
                        color: AppColors.primary, size: 18),
                    const SizedBox(width: 8),
                    Text(
                      _isCompanySlip
                          ? _t(
                              en: 'MyTogether Official Bank Account',
                              mm: 'MyTogether တရားဝင် ဘဏ်အကောင့်',
                              th: 'บัญชีธนาคารทางการ MyTogether',
                            )
                          : _t(
                              en: 'Shop Bank Account Details',
                              mm: 'ဆိုင်၏ ဘဏ်အကောင့် အချက်အလက်',
                              th: 'ข้อมูลบัญชีธนาคารของร้าน',
                            ),
                      style: GoogleFonts.poppins(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF1E293B),
                      ),
                    ),
                  ],
                ),
                const Divider(height: 20, color: Color(0xFFF1F5F9)),

                if (_isLoadingBankDetails)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(child: CustomLoadingIndicator(size: 24)),
                  )
                else ...[
                  if (accNumber != null && accNumber.trim().isNotEmpty) ...[
                    Text(
                      _t(
                        en: 'Account Number:',
                        mm: 'ဘဏ်အကောင့်နံပါတ်:',
                        th: 'เลขที่บัญชี:',
                      ),
                      style: GoogleFonts.poppins(
                        fontSize: 11,
                        color: const Color(0xFF64748B),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          accNumber,
                          style: GoogleFonts.jetBrainsMono(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF0F172A),
                          ),
                        ),
                        InkWell(
                          onTap: () {
                            Clipboard.setData(ClipboardData(text: accNumber));
                            AppDialog.showToast(
                              context,
                              _t(
                                en: 'Account number copied!',
                                mm: 'အကောင့်နံပါတ် ကူးယူပြီးပါပြီ!',
                                th: 'คัดลอกเลขบัญชีแล้ว!',
                              ),
                            );
                          },
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              children: [
                                const Icon(PhosphorIconsRegular.copy, size: 13),
                                const SizedBox(width: 4),
                                Text(
                                  _t(
                                    en: 'Copy',
                                    mm: 'ကူးယူရန်',
                                    th: 'คัดลอก',
                                  ),
                                  style: GoogleFonts.poppins(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],

                  if (accName != null && accName.trim().isNotEmpty) ...[
                    Text(
                      _t(
                        en: 'Account Name:',
                        mm: 'အကောင့်ပိုင်ရှင်အမည်:',
                        th: 'ชื่อบัญชี:',
                      ),
                      style: GoogleFonts.poppins(
                        fontSize: 11,
                        color: const Color(0xFF64748B),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      accName,
                      style: GoogleFonts.poppins(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: const Color(0xFF1E293B),
                      ),
                    ),
                  ],

                  if (_isCompanySlip) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDF4),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFBBF7D0)),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            PhosphorIconsFill.shieldCheck,
                            color: Color(0xFF16A34A),
                            size: 16,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _bridgeOnline
                                  ? _t(
                                      en: '${_companyBankName ?? "KBANK"} • Zero-Screenshot Auto-Verify in 5 seconds after transfer',
                                      mm: '${_companyBankName ?? "KBANK"} • ငွေလွှဲပြီး ၅ စက္ကန့်အတွင်း စလစ်တင်စရာမလိုဘဲ အော်တိုအတည်ပြုပေးမည်',
                                      th: '${_companyBankName ?? "KBANK"} • ยืนยันอัตโนมัติใน 5 วินาที ไม่ต้องแนบสลิป',
                                    )
                                  : _t(
                                      en: '${_companyBankName ?? "KBANK"} • Instant Auto-Verify after slip upload',
                                      mm: '${_companyBankName ?? "KBANK"} • စလစ်တင်ပြီး ၁ စက္ကန့်အတွင်း အော်တိုအတည်ပြုပေးမည်',
                                      th: '${_companyBankName ?? "KBANK"} • ตรวจสอบสลิปอัตโนมัติทันที',
                                    ),
                              style: GoogleFonts.poppins(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF15803D),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (dynamicQrPayload != null &&
                      dynamicQrPayload.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: RepaintBoundary(
                        key: _companyQrKey,
                        child: Container(
                          width: 190,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 160,
                                height: 160,
                                child: PrettyQrView.data(
                                  data: dynamicQrPayload,
                                  errorCorrectLevel: QrErrorCorrectLevel.M,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _payableTotal.toFormattedPrice(),
                                style: GoogleFonts.poppins(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton.icon(
                        onPressed: _isSavingQr ? null : _saveCompanyQrToGallery,
                        icon: const Icon(PhosphorIconsRegular.downloadSimple, size: 15),
                        label: Text(
                          _t(
                            en: 'Save QR Code',
                            mm: 'QR သိမ်းမည်',
                            th: 'บันทึก QR โค้ด',
                          ),
                          style: GoogleFonts.poppins(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ] else if (qrUrl != null && qrUrl.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Center(
                      child: RepaintBoundary(
                        key: _companyQrKey,
                        child: Container(
                          height: 160,
                          width: 160,
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          padding: const EdgeInsets.all(6),
                          child: CachedNetworkImage(
                            imageUrl: qrUrl,
                            fit: BoxFit.contain,
                            errorWidget: (_, _, _) => const Icon(
                              PhosphorIconsFill.qrCode,
                              size: 48,
                              color: Colors.grey,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Center(
                      child: TextButton.icon(
                        onPressed: _isSavingQr ? null : _saveCompanyQrToGallery,
                        icon: const Icon(PhosphorIconsRegular.downloadSimple, size: 15),
                        label: Text(
                          _t(
                            en: 'Save QR Code',
                            mm: 'QR သိမ်းမည်',
                            th: 'บันทึก QR โค้ด',
                          ),
                          style: GoogleFonts.poppins(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (_isCompanySlip && _bridgeOnline) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF6FF),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFBFDBFE)),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Color(0xFF2563EB),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _t(
                                en: 'Waiting for transfer (${_payableTotal.toFormattedPrice()}) — auto-detecting...',
                                mm: 'ငွေဝင်မှု (${_payableTotal.toFormattedPrice()}) ကို အော်တိုစောင့်ကြည့်နေသည်...',
                                th: 'กำลังรอตรวจจับยอดโอน (${_payableTotal.toFormattedPrice()}) อัตโนมัติ...',
                              ),
                              style: GoogleFonts.poppins(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: const Color(0xFF1D4ED8),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Zero-Screenshot Mode: hide big Slip Upload box when K BIZ Bridge is online;
          // show only a quiet EasySlip fallback toggle in case customer needs manual backup.
          if (_isCompanySlip && _bridgeOnline && !_showFallbackSlipSection) ...[
            Center(
              child: TextButton(
                onPressed: () =>
                    setState(() => _showFallbackSlipSection = true),
                child: Text(
                  _t(
                    en: 'Paid already and not confirmed after 1 min? Upload slip instead',
                    mm: 'ငွေလွှဲပြီး ၁ မိနစ်ကျော် မအတည်ပြုသေးပါက စလစ်တင်ရန် နှိပ်ပါ',
                    th: 'โอนเงินแล้วเกิน 1 นาทียังไม่ยืนยัน? แตะเพื่อแนบสลิป',
                  ),
                  textAlign: TextAlign.center,
                  style: GoogleFonts.poppins(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: const Color(0xFF64748B),
                    decoration: TextDecoration.underline,
                  ),
                ),
              ),
            ),
          ] else ...[
            // Upload Slip Section (shown for manual SLIP, offline bridge, or user-opened EasySlip fallback)
            Text(
              _isCompanySlip
                  ? _t(
                      en: 'Backup Slip Auto-Verify (EasySlip)',
                      mm: 'စလစ်တင်ပြီး အော်တိုအတည်ပြုရန် (Backup)',
                      th: 'แนบสลิปเพื่อตรวจสอบอัตโนมัติ (สำรอง)',
                    )
                  : _t(
                      en: 'Upload Payment Slip',
                      mm: 'ငွေလွှဲစလစ် တင်ရန်',
                      th: 'แนบสลิปการโอนเงิน',
                    ),
              style: GoogleFonts.poppins(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: const Color(0xFF1E293B),
              ),
            ),
            const SizedBox(height: 8),

            GestureDetector(
              onTap: _pickReceiptImage,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: _receiptImage != null
                        ? AppColors.primary
                        : const Color(0xFFCBD5E1),
                    style: BorderStyle.solid,
                    width: _receiptImage != null ? 1.5 : 1,
                  ),
                ),
                child: _receiptImage != null
                    ? Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.memory(
                              _receiptImage!.bytes,
                              width: 60,
                              height: 60,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _t(
                                    en: 'Receipt slip selected',
                                    mm: 'စလစ် ပုံရိပ် ရွေးချယ်ပြီးပါပြီ',
                                    th: 'เลือกรูปสลิปแล้ว',
                                  ),
                                  style: GoogleFonts.poppins(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: const Color(0xFF1E293B),
                                  ),
                                ),
                                Text(
                                  _t(
                                    en: 'Tap to change photo',
                                    mm: 'ဓာတ်ပုံ ပြန်ပြောင်းရန် နှိပ်ပါ',
                                    th: 'แตะเพื่อเปลี่ยนรูป',
                                  ),
                                  style: GoogleFonts.poppins(
                                    fontSize: 11,
                                    color: const Color(0xFF64748B),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(PhosphorIconsRegular.trash,
                                color: Colors.red),
                            onPressed: () =>
                                setState(() => _receiptImage = null),
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          const Icon(
                            PhosphorIconsBold.cameraPlus,
                            size: 32,
                            color: AppColors.primary,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _t(
                              en: 'Tap to select payment slip',
                              mm: 'စလစ်ဓာတ်ပုံ ရွေးချယ်ရန် နှိပ်ပါ',
                              th: 'แตะเพื่อเลือกรูปสลิป',
                            ),
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFF1E293B),
                            ),
                          ),
                          Text(
                            _t(
                              en: 'Choose from gallery or take a photo',
                              mm: 'ဖုန်းထဲမှ ပုံရွေးချယ်ပါ သို့မဟုတ် ဓာတ်ပုံရိုက်ပါ',
                              th: 'เลือกจากแกลเลอรีหรือถ่ายภาพ',
                            ),
                            style: GoogleFonts.poppins(
                              fontSize: 11,
                              color: const Color(0xFF94A3B8),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 20),

            // Submit button
            PrimaryGradientButton(
              height: 48,
              isLoading: _isUploadingSlip,
              onPressed: _receiptImage != null && !_isUploadingSlip
                  ? _submitSlip
                  : null,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(PhosphorIconsBold.uploadSimple,
                      color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Text(
                    _t(
                      en: 'Submit Slip & Confirm',
                      mm: 'စလစ်တင်ပြီး အတည်ပြုမည်',
                      th: 'ส่งสลิปและยืนยัน',
                    ),
                    style: GoogleFonts.poppins(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
