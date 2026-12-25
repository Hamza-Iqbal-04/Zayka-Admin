import 'dart:async';
import 'package:flutter/material.dart';
import '../../../constants.dart';
import '../../../services/pos/customer_address_lookup_service.dart';
import '../../../services/pos/pos_service.dart';
import '../../../theme/app_theme_tokens.dart';
import '../../../Widgets/pos_touch_keyboard.dart';

/// Shows a modern, Odoo-grade delivery details dialog with customer phone lookup,
/// saved addresses picker, and automatic Firestore profile synchronization.
void showDeliveryDetailsModal(BuildContext context, PosService pos) {
  showDialog(
    context: context,
    builder: (ctx) => _DeliveryDetailsDialogContent(pos: pos),
  );
}

class _CountryCodeItem {
  final String name;
  final String dialCode;
  final String flag;
  const _CountryCodeItem({
    required this.name,
    required this.dialCode,
    required this.flag,
  });
}

const List<_CountryCodeItem> _kCountryCodes = [
  _CountryCodeItem(name: 'Qatar', dialCode: '+974', flag: '🇶🇦'),
  _CountryCodeItem(name: 'Saudi Arabia', dialCode: '+966', flag: '🇸🇦'),
  _CountryCodeItem(name: 'United Arab Emirates', dialCode: '+971', flag: '🇦🇪'),
  _CountryCodeItem(name: 'Kuwait', dialCode: '+965', flag: '🇰🇼'),
  _CountryCodeItem(name: 'Bahrain', dialCode: '+973', flag: '🇧🇭'),
  _CountryCodeItem(name: 'Oman', dialCode: '+968', flag: '🇴🇲'),
  _CountryCodeItem(name: 'India', dialCode: '+91', flag: '🇮🇳'),
  _CountryCodeItem(name: 'Pakistan', dialCode: '+92', flag: '🇵🇰'),
  _CountryCodeItem(name: 'United Kingdom', dialCode: '+44', flag: '🇬🇧'),
  _CountryCodeItem(name: 'United States', dialCode: '+1', flag: '🇺🇸'),
  _CountryCodeItem(name: 'Canada', dialCode: '+1', flag: '🇨🇦'),
  _CountryCodeItem(name: 'Philippines', dialCode: '+63', flag: '🇵🇭'),
  _CountryCodeItem(name: 'Egypt', dialCode: '+20', flag: '🇪🇬'),
  _CountryCodeItem(name: 'Jordan', dialCode: '+962', flag: '🇯🇴'),
  _CountryCodeItem(name: 'Lebanon', dialCode: '+961', flag: '🇱🇧'),
  _CountryCodeItem(name: 'Bangladesh', dialCode: '+880', flag: '🇧🇩'),
  _CountryCodeItem(name: 'Sri Lanka', dialCode: '+94', flag: '🇱🇰'),
  _CountryCodeItem(name: 'Nepal', dialCode: '+977', flag: '🇳🇵'),
  _CountryCodeItem(name: 'Turkey', dialCode: '+90', flag: '🇹🇷'),
];

class _DeliveryDetailsDialogContent extends StatefulWidget {
  final PosService pos;
  const _DeliveryDetailsDialogContent({required this.pos});

  @override
  State<_DeliveryDetailsDialogContent> createState() =>
      __DeliveryDetailsDialogContentState();
}

class __DeliveryDetailsDialogContentState
    extends State<_DeliveryDetailsDialogContent> {
  late TextEditingController _phoneController;
  late TextEditingController _nameController;
  late TextEditingController _emailController;
  late TextEditingController _addressController;
  late TextEditingController _suiteController;
  late TextEditingController _feeController;

  Timer? _debounceTimer;
  bool _isSearching = false;
  bool _saveToProfile = true;
  bool _showNewAddressForm = false;
  bool _lookupCancelled = false;
  
  String _selectedCountryCode = '+974';
  String _selectedCountryFlag = '🇶🇦';
  
  CustomerProfileResult? _foundProfile;
  CustomerSavedAddress? _selectedSavedAddress;
  
  String? _phoneError;
  String? _addressError;

  String get _fullPhoneNumber {
    final text = _phoneController.text.trim();
    if (text.isEmpty) return '';
    if (text.startsWith('+')) return text;
    return '$_selectedCountryCode $text';
  }

  @override
  void initState() {
    super.initState();
    final initialPhone = widget.pos.customerPhone ?? '';
    final initialName = widget.pos.customerName == 'Walk-in Customer'
        ? ''
        : widget.pos.customerName;

    String parsedLocal = initialPhone.trim();
    if (parsedLocal.isNotEmpty) {
      bool matchedKnownCode = false;
      for (final item in _kCountryCodes) {
        if (parsedLocal.startsWith(item.dialCode)) {
          _selectedCountryCode = item.dialCode;
          _selectedCountryFlag = item.flag;
          parsedLocal = parsedLocal.substring(item.dialCode.length).trim();
          matchedKnownCode = true;
          break;
        }
      }
      if (!matchedKnownCode) {
        final customMatch =
            RegExp(r'^(\+\d{1,4})\s+(.*)$').firstMatch(parsedLocal);
        if (customMatch != null) {
          _selectedCountryCode = customMatch.group(1)!;
          _selectedCountryFlag = '🌐';
          parsedLocal = customMatch.group(2)!.trim();
        }
      }
    }

    _phoneController = TextEditingController(text: parsedLocal);
    _nameController = TextEditingController(text: initialName);
    _emailController = TextEditingController(text: widget.pos.customerEmail ?? '');
    _addressController =
        TextEditingController(text: widget.pos.deliveryAddress ?? '');
    _suiteController =
        TextEditingController(text: widget.pos.deliveryBuildingSuite ?? '');
    _feeController = TextEditingController(
      text: widget.pos.deliveryFee > 0
          ? widget.pos.deliveryFee.toStringAsFixed(2)
          : '',
    );

    if (parsedLocal.length >= 3) {
      _performPhoneLookup(_fullPhoneNumber);
    } else {
      _showNewAddressForm = true;
    }
  }

  @override
  void dispose() {
    _lookupCancelled = true;
    _debounceTimer?.cancel();
    _phoneController.dispose();
    _nameController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _suiteController.dispose();
    _feeController.dispose();
    super.dispose();
  }

  void _onPhoneChanged(String val) {
    _debounceTimer?.cancel();
    
    if (_phoneError != null) setState(() => _phoneError = null);
    
    final local = val.trim();
    if (local.length < 3) {
      if (_foundProfile != null || !_showNewAddressForm) {
        setState(() {
          _foundProfile = null;
          _selectedSavedAddress = null;
          _showNewAddressForm = true;
        });
      }
      return;
    }

    final full = _fullPhoneNumber;
    _debounceTimer = Timer(const Duration(milliseconds: 400), () {
      _performPhoneLookup(full);
    });
  }

  int _lookupGeneration = 0;

  Future<void> _performPhoneLookup(String phone) async {
    if (!mounted || _lookupCancelled) return;
    final gen = ++_lookupGeneration;
    setState(() => _isSearching = true);

    try {
      final result =
          await CustomerAddressLookupService.instance.findCustomerByPhone(phone);
      if (!mounted || _lookupCancelled || gen != _lookupGeneration) return;

      setState(() {
        _isSearching = false;
        _foundProfile = result;

        if (result != null) {
          if (_nameController.text.trim().isEmpty && result.name.isNotEmpty) {
            _nameController.text = result.name;
          }
          if (_emailController.text.trim().isEmpty &&
              (result.email ?? '').isNotEmpty) {
            _emailController.text = result.email!;
          }

          if (result.addresses.isNotEmpty) {
            _showNewAddressForm = false;

            // If current address is empty, select the first saved address
            if (_addressController.text.trim().isEmpty) {
              final defaultAddress = result.addresses.firstWhere(
                (a) => a.isDefault,
                orElse: () => result.addresses.first,
              );
              _selectSavedAddress(defaultAddress);
            } else {
              // Try to match current address to a saved one
              final currentText = _addressController.text.trim().toLowerCase();
              try {
                final matched = result.addresses.firstWhere(
                    (a) => a.address.toLowerCase() == currentText);
                _selectedSavedAddress = matched;
              } catch (_) {
                _selectedSavedAddress = null;
                _showNewAddressForm = true;
              }
            }
          } else {
            _selectedSavedAddress = null;
            _showNewAddressForm = true;
          }
        } else {
          _selectedSavedAddress = null;
          _showNewAddressForm = true;
        }
      });
    } catch (e) {
      if (mounted && !_lookupCancelled && gen == _lookupGeneration) {
        setState(() {
          _isSearching = false;
          _foundProfile = null;
          _selectedSavedAddress = null;
        });
      }
    }
  }

  void _selectSavedAddress(CustomerSavedAddress saved) {
    setState(() {
      _selectedSavedAddress = saved;
      _addressController.text = saved.address;
      if (saved.buildingSuite != null && saved.buildingSuite!.isNotEmpty) {
        _suiteController.text = saved.buildingSuite!;
      }
      _showNewAddressForm = false;
      _addressError = null;
    });
  }

  void _showCountryCodePicker(BuildContext context) {
    final searchCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogCtx) {
        String searchQuery = '';
        return StatefulBuilder(
          builder: (context, setModalState) {
            final colors = context.appColors;
            final query = searchQuery.trim().toLowerCase();

            final filtered = _kCountryCodes.where((c) {
              if (query.isEmpty) return true;
              return c.name.toLowerCase().contains(query) ||
                  c.dialCode.contains(query);
            }).toList();

            return Dialog(
              backgroundColor: colors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: colors.border),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420, maxHeight: 540),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(20),
                  child: TouchDialogKeyboardHost(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Select Country Code',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.bold,
                              color: colors.textPrimary,
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(dialogCtx),
                            icon: Icon(Icons.close, size: 20, color: colors.textMuted),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Builder(
                        builder: (kbCtx) => TextField(
                          controller: searchCtrl,
                          onTap: () => TouchKeyboardScope.openFor(
                            kbCtx,
                            searchCtrl,
                            label: 'Search Country Code',
                            onChanged: (val) =>
                                setModalState(() => searchQuery = val),
                          ),
                          style: TextStyle(fontSize: 14, color: colors.textPrimary),
                          decoration: InputDecoration(
                            hintText: 'Search country or code (e.g. Qatar, 974)...',
                            hintStyle: TextStyle(fontSize: 13, color: colors.textMuted),
                            prefixIcon: Icon(Icons.search, size: 18, color: colors.textMuted),
                            suffixIcon: TouchKeyboardSuffixButton(
                              textController: searchCtrl,
                              label: 'Search Country Code',
                              onChanged: (val) =>
                                  setModalState(() => searchQuery = val),
                            ),
                            isDense: true,
                            filled: true,
                            fillColor: colors.surfaceSubtle,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: colors.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: colors.border),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: colors.primary, width: 1.5),
                            ),
                          ),
                          onChanged: (val) {
                            setModalState(() => searchQuery = val);
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: filtered.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.flag_outlined,
                                        size: 36, color: colors.textMuted),
                                    const SizedBox(height: 8),
                                    Text(
                                      'No country found',
                                      style: TextStyle(color: colors.textMuted, fontSize: 13),
                                    ),
                                    if (query.startsWith('+') || int.tryParse(query) != null) ...[
                                      const SizedBox(height: 12),
                                      ElevatedButton(
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: colors.primary,
                                          foregroundColor: Colors.white,
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(10),
                                          ),
                                        ),
                                        onPressed: () {
                                          final code = query.startsWith('+') ? query : '+$query';
                                          setState(() {
                                            _selectedCountryCode = code;
                                            _selectedCountryFlag = '🌐';
                                          });
                                          Navigator.pop(dialogCtx);
                                          if (_phoneController.text.trim().length >= 3) {
                                            _onPhoneChanged(_phoneController.text);
                                          }
                                        },
                                        child: Text('Use "$query" as code'),
                                      ),
                                    ],
                                  ],
                                ),
                              )
                            : ListView.separated(
                                itemCount: filtered.length,
                                separatorBuilder: (_, __) =>
                                    Divider(height: 1, color: colors.border.withValues(alpha: 0.5)),
                                itemBuilder: (context, idx) {
                                  final item = filtered[idx];
                                  final isSelected = item.dialCode == _selectedCountryCode;
                                  return ListTile(
                                    contentPadding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 2),
                                    dense: true,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    tileColor: isSelected
                                        ? colors.primary.withValues(alpha: 0.08)
                                        : null,
                                    leading: Text(
                                      item.flag,
                                      style: const TextStyle(fontSize: 22),
                                    ),
                                    title: Text(
                                      item.name,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: isSelected
                                            ? FontWeight.bold
                                            : FontWeight.w500,
                                        color: colors.textPrimary,
                                      ),
                                    ),
                                    trailing: Text(
                                      item.dialCode,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                        color: isSelected
                                            ? colors.primary
                                            : colors.textSecondary,
                                      ),
                                    ),
                                    onTap: () {
                                      setState(() {
                                        _selectedCountryCode = item.dialCode;
                                        _selectedCountryFlag = item.flag;
                                      });
                                      Navigator.pop(dialogCtx);
                                      if (_phoneController.text.trim().length >= 3) {
                                        _onPhoneChanged(_phoneController.text);
                                      }
                                    },
                                  );
                                },
                              ),
                      ),
                    ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(searchCtrl.dispose);
  }

  bool _validate() {
    bool isValid = true;
    final local = _phoneController.text.trim();
    final address = _addressController.text.trim();

    if (local.isEmpty || local.length < 3) {
      setState(() => _phoneError = 'Valid phone number is required');
      isValid = false;
    } else {
      setState(() => _phoneError = null);
    }

    if (address.isEmpty) {
      setState(() {
        _addressError = 'Delivery address is required';
        _showNewAddressForm = true;
      });
      isValid = false;
    } else {
      setState(() => _addressError = null);
    }

    return isValid;
  }

  void _onSave() {
    if (!_validate()) return;

    // Capture values synchronously before closing dialog
    final phone = _fullPhoneNumber;
    final address = _addressController.text.trim();
    final name = _nameController.text.trim().isEmpty
        ? 'Walk-in Customer'
        : _nameController.text.trim();
    final email = _emailController.text.trim().isEmpty
        ? null
        : _emailController.text.trim();
    final parsedFee = double.tryParse(_feeController.text.trim()) ?? 0.0;
    final fee = parsedFee < 0 ? 0.0 : parsedFee;
    final suite = _suiteController.text.trim().isEmpty
        ? null
        : _suiteController.text.trim();
        
    final shouldSave = _saveToProfile && _showNewAddressForm;
    final profileUid = _foundProfile?.uid;
    final profileCol = _foundProfile?.collectionName;

    // Cancel in-flight operations
    _debounceTimer?.cancel();
    _lookupCancelled = true;

    // Update POS State synchronously
    widget.pos.setCustomer(name, phone: phone, email: email);
    widget.pos.setDeliveryDetails(
      address: address,
      buildingSuite: suite,
      fee: fee,
      latitude: _selectedSavedAddress?.latitude,
      longitude: _selectedSavedAddress?.longitude,
    );

    // Close Dialog immediately
    if (mounted) Navigator.pop(context);

    // Fire and forget background save
    if (shouldSave) {
      CustomerAddressLookupService.instance.saveAddressToCustomerProfileBackground(
        phone: phone,
        name: name,
        address: address,
        email: email,
        buildingSuite: suite,
        existingUid: profileUid,
        existingCollection: profileCol,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 560),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: colors.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.4 : 0.12),
                blurRadius: 32,
                offset: const Offset(0, 16),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: TouchDialogKeyboardHost(
              child: Builder(
                builder: (modalCtx) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                // Header Banner
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.1),
                    border: Border(bottom: BorderSide(color: colors.border)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: colors.primary.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          Icons.delivery_dining,
                          color: colors.primary,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Delivery Order Details',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Customer info & delivery address lookup',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icon(Icons.close, color: colors.textMuted),
                        tooltip: 'Close',
                      ),
                    ],
                  ),
                ),

                // Form Content
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Customer Phone Field
                        Text(
                          'CUSTOMER PHONE NUMBER *',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.8,
                            color: _phoneError != null ? colors.danger : colors.textMuted,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _phoneController,
                          keyboardType: TextInputType.phone,
                          textInputAction: TextInputAction.next,
                          onTap: () => TouchKeyboardScope.openFor(
                            modalCtx,
                            _phoneController,
                            label: 'Customer Phone',
                            onChanged: _onPhoneChanged,
                            initialSymbols: true,
                          ),
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                          onChanged: _onPhoneChanged,
                          decoration: InputDecoration(
                            hintText: '5555 1234',
                            prefixIcon: IntrinsicWidth(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(width: 8),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap: () => _showCountryCodePicker(context),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 8),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            _selectedCountryFlag,
                                            style: const TextStyle(fontSize: 18),
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            _selectedCountryCode,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w700,
                                              color: colors.textPrimary,
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          Icon(
                                            Icons.arrow_drop_down_rounded,
                                            size: 20,
                                            color: colors.textMuted,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Container(
                                    height: 22,
                                    width: 1,
                                    color: colors.border,
                                    margin: const EdgeInsets.symmetric(horizontal: 6),
                                  ),
                                ],
                              ),
                            ),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_isSearching)
                                  Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: colors.primary,
                                      ),
                                    ),
                                  )
                                else if (_foundProfile != null)
                                  const Tooltip(
                                    message: 'Customer matched in database',
                                    child: Icon(Icons.check_circle_rounded,
                                        color: Colors.green, size: 20),
                                  ),
                                TouchKeyboardSuffixButton(
                                  textController: _phoneController,
                                  label: 'Customer Phone',
                                  initialSymbols: true,
                                  onChanged: _onPhoneChanged,
                                ),
                              ],
                            ),
                            filled: true,
                            fillColor: colors.surfaceSubtle,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                  color: _phoneError != null ? colors.danger : colors.border),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                  color: _phoneError != null ? colors.danger : colors.border),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                  color: _phoneError != null ? colors.danger : colors.primary,
                                  width: 2),
                            ),
                          ),
                        ),
                        if (_phoneError != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, left: 4),
                            child: Text(
                              _phoneError!,
                              style: TextStyle(
                                  color: colors.danger,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                        const SizedBox(height: 20),

                        // Saved Profile Chips (if found)
                        if (_foundProfile != null) ...[
                          Row(
                            children: [
                              Icon(Icons.person_pin_rounded,
                                  size: 16, color: colors.primary),
                              const SizedBox(width: 6),
                              Text(
                                'CUSTOMER PROFILE',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.8,
                                  color: colors.primary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: colors.primary.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: colors.primary.withValues(alpha: 0.2)),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.person, size: 18, color: colors.primary),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _nameController.text.isEmpty ? 'Walk-in Customer' : _nameController.text,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: colors.textPrimary,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_emailController.text.isNotEmpty) ...[
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: colors.surfaceSubtle,
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(color: colors.border),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.email, size: 18, color: colors.textMuted),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _emailController.text,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: colors.textSecondary,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 20),
                        ] else ...[
                          // Manual Customer Name & Email Fields Row
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'CUSTOMER NAME',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.8,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    TextField(
                                      controller: _nameController,
                                      textInputAction: TextInputAction.next,
                                      onTap: () => TouchKeyboardScope.openFor(
                                        modalCtx,
                                        _nameController,
                                        label: 'Customer Name',
                                      ),
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: colors.textPrimary,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'Full Name',
                                        suffixIcon: TouchKeyboardSuffixButton(
                                          textController: _nameController,
                                          label: 'Customer Name',
                                        ),
                                        prefixIcon: Icon(Icons.person_outline,
                                            color: colors.textMuted, size: 20),
                                        filled: true,
                                        fillColor: colors.surfaceSubtle,
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: BorderSide(color: colors.border),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: BorderSide(color: colors.border),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(14),
                                          borderSide: BorderSide(color: colors.primary, width: 2),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'EMAIL ADDRESS',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.8,
                                        color: colors.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Builder(
                                      builder: (emailCtx) => TextField(
                                        controller: _emailController,
                                        keyboardType: TextInputType.emailAddress,
                                        textInputAction: TextInputAction.next,
                                        onTap: () => TouchKeyboardScope.openFor(
                                          emailCtx,
                                          _emailController,
                                          label: 'Customer Email',
                                        ),
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: colors.textPrimary,
                                        ),
                                        decoration: InputDecoration(
                                          hintText: 'customer@example.com',
                                          prefixIcon: Icon(Icons.email_outlined,
                                              color: colors.textMuted, size: 20),
                                          suffixIcon: TouchKeyboardSuffixButton(
                                            textController: _emailController,
                                            label: 'Customer Email',
                                          ),
                                          filled: true,
                                          fillColor: colors.surfaceSubtle,
                                          border: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(14),
                                            borderSide: BorderSide(color: colors.border),
                                          ),
                                          enabledBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(14),
                                            borderSide: BorderSide(color: colors.border),
                                          ),
                                          focusedBorder: OutlineInputBorder(
                                            borderRadius: BorderRadius.circular(14),
                                            borderSide: BorderSide(color: colors.primary, width: 2),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 20),
                        ],

                        // Saved Addresses Vertical Cards
                        if (_foundProfile != null && _foundProfile!.addresses.isNotEmpty) ...[
                          Row(
                            children: [
                              Icon(Icons.bookmark_added_outlined,
                                  size: 16, color: colors.primary),
                              const SizedBox(width: 6),
                              Text(
                                'SAVED ADDRESSES (${_foundProfile!.addresses.length})',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.8,
                                  color: colors.primary,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Column(
                            children: _foundProfile!.addresses.take(3).map((saved) {
                              final isSelected = _selectedSavedAddress?.id == saved.id ||
                                  (!_showNewAddressForm && _addressController.text.trim() == saved.address.trim());

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: () => _selectSavedAddress(saved),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                                    decoration: BoxDecoration(
                                      color: isSelected ? colors.primary.withValues(alpha: 0.1) : colors.surfaceSubtle,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: isSelected ? colors.primary : colors.border,
                                        width: isSelected ? 2 : 1,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(8),
                                          decoration: BoxDecoration(
                                            color: isSelected ? colors.primary : colors.border,
                                            shape: BoxShape.circle,
                                          ),
                                          child: Icon(
                                            saved.label.toLowerCase().contains('office') ||
                                                    saved.label.toLowerCase().contains('work')
                                                ? Icons.business
                                                : Icons.home_rounded,
                                            size: 16,
                                            color: isSelected ? Colors.white : colors.textMuted,
                                          ),
                                        ),
                                        const SizedBox(width: 14),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                saved.label,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w800,
                                                  color: isSelected ? colors.primary : colors.textPrimary,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                saved.address,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: colors.textSecondary,
                                                  height: 1.3,
                                                ),
                                              ),
                                              if (saved.buildingSuite != null && saved.buildingSuite!.isNotEmpty)
                                                Padding(
                                                  padding: const EdgeInsets.only(top: 2),
                                                  child: Text(
                                                    saved.buildingSuite!,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: colors.textMuted,
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        if (isSelected)
                                          Icon(Icons.check_circle_rounded, color: colors.primary, size: 24),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                          if (!_showNewAddressForm)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Center(
                                child: TextButton.icon(
                                  onPressed: () {
                                    setState(() {
                                      _showNewAddressForm = true;
                                      _selectedSavedAddress = null;
                                      _addressController.clear();
                                      _suiteController.clear();
                                    });
                                  },
                                  icon: const Icon(Icons.add_location_alt_outlined, size: 18),
                                  label: const Text('Enter a new address instead',
                                      style: TextStyle(fontWeight: FontWeight.w700)),
                                  style: TextButton.styleFrom(
                                    foregroundColor: colors.primary,
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(height: 10),
                        ],

                        // New Address Form (Animated CrossFade)
                        AnimatedCrossFade(
                          duration: const Duration(milliseconds: 300),
                          crossFadeState: _showNewAddressForm ? CrossFadeState.showSecond : CrossFadeState.showFirst,
                          firstChild: const SizedBox(width: double.infinity),
                          secondChild: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Divider(color: colors.border),
                              const SizedBox(height: 16),
                              
                              Text(
                                'STREET ADDRESS / AREA / ZONE *',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.8,
                                  color: _addressError != null ? colors.danger : colors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 6),
                              TextField(
                                controller: _addressController,
                                maxLines: 2,
                                textInputAction: TextInputAction.next,
                                onTap: () => TouchKeyboardScope.openFor(
                                  modalCtx,
                                  _addressController,
                                  label: 'Street Address',
                                  onChanged: (_) {
                                    if (_addressError != null) {
                                      setState(() => _addressError = null);
                                    }
                                  },
                                ),
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: colors.textPrimary,
                                ),
                                onChanged: (_) {
                                  if (_addressError != null) setState(() => _addressError = null);
                                },
                                decoration: InputDecoration(
                                  hintText: 'e.g. Al Sadd, Street 840, Zone 39',
                                  suffixIcon: TouchKeyboardSuffixButton(
                                    textController: _addressController,
                                    label: 'Street Address',
                                    onChanged: (_) {
                                      if (_addressError != null) {
                                        setState(() => _addressError = null);
                                      }
                                    },
                                  ),
                                  prefixIcon: Icon(Icons.location_on_outlined,
                                      color: colors.primary, size: 20),
                                  filled: true,
                                  fillColor: colors.surfaceSubtle,
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide(
                                        color: _addressError != null ? colors.danger : colors.border),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide(
                                        color: _addressError != null ? colors.danger : colors.border),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    borderSide: BorderSide(
                                        color: _addressError != null ? colors.danger : colors.primary,
                                        width: 2),
                                  ),
                                ),
                              ),
                              if (_addressError != null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6, left: 4),
                                  child: Text(
                                    _addressError!,
                                    style: TextStyle(
                                        color: colors.danger,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600),
                                  ),
                                ),
                              const SizedBox(height: 14),

                               // Building / Suite Field
                               Column(
                                 crossAxisAlignment: CrossAxisAlignment.start,
                                 children: [
                                   Text(
                                     'BUILDING / APT / SUITE',
                                     style: TextStyle(
                                       fontSize: 11,
                                       fontWeight: FontWeight.w800,
                                       letterSpacing: 0.8,
                                       color: colors.textMuted,
                                     ),
                                   ),
                                   const SizedBox(height: 6),
                                   Builder(
                                     builder: (kbCtx) => TextField(
                                       controller: _suiteController,
                                       textInputAction: TextInputAction.next,
                                       onTap: () => TouchKeyboardScope.openFor(
                                         kbCtx,
                                         _suiteController,
                                         label: 'Building / Apt / Suite',
                                       ),
                                       style: TextStyle(
                                         fontSize: 14,
                                         fontWeight: FontWeight.w600,
                                         color: colors.textPrimary,
                                       ),
                                       decoration: InputDecoration(
                                         hintText: 'Bldg 12, Apt 4B',
                                         prefixIcon: Icon(Icons.apartment_outlined,
                                             color: colors.textMuted, size: 20),
                                         suffixIcon: TouchKeyboardSuffixButton(
                                           textController: _suiteController,
                                           label: 'Building / Apt / Suite',
                                         ),
                                         filled: true,
                                       fillColor: colors.surfaceSubtle,
                                       border: OutlineInputBorder(
                                         borderRadius: BorderRadius.circular(14),
                                         borderSide: BorderSide(color: colors.border),
                                       ),
                                       enabledBorder: OutlineInputBorder(
                                         borderRadius: BorderRadius.circular(14),
                                         borderSide: BorderSide(color: colors.border),
                                       ),
                                       focusedBorder: OutlineInputBorder(
                                         borderRadius: BorderRadius.circular(14),
                                         borderSide:
                                             BorderSide(color: colors.primary, width: 2),
                                       ),
                                     ),
                                   ),
                                 ),
                                 ],
                               ),
                               const SizedBox(height: 14),

                               // Save Address to Customer Profile Switch
                               InkWell(
                                 borderRadius: BorderRadius.circular(12),
                                 onTap: () {
                                   setState(() => _saveToProfile = !_saveToProfile);
                                 },
                                 child: Container(
                                   padding: const EdgeInsets.symmetric(
                                       horizontal: 12, vertical: 8),
                                   decoration: BoxDecoration(
                                     color: colors.surfaceSubtle,
                                     borderRadius: BorderRadius.circular(12),
                                     border: Border.all(color: colors.border),
                                   ),
                                   child: Row(
                                     children: [
                                       Checkbox(
                                         value: _saveToProfile,
                                         activeColor: colors.primary,
                                         onChanged: (val) {
                                           setState(() => _saveToProfile = val ?? true);
                                         },
                                       ),
                                       const SizedBox(width: 4),
                                       Expanded(
                                         child: Text(
                                           'Save address to customer profile for future orders',
                                           style: TextStyle(
                                             fontSize: 12.5,
                                             fontWeight: FontWeight.w600,
                                             color: colors.textPrimary,
                                           ),
                                         ),
                                       ),
                                     ],
                                   ),
                                 ),
                               ),
                             ],
                           ),
                         ),

                         // ── DELIVERY FEE (ALWAYS VISIBLE & EDITABLE) ─────────
                         const SizedBox(height: 16),
                         Divider(color: colors.border),
                         const SizedBox(height: 12),
                         Column(
                           crossAxisAlignment: CrossAxisAlignment.start,
                           children: [
                             Row(
                               children: [
                                 Icon(Icons.two_wheeler_rounded,
                                     size: 16, color: colors.primary),
                                 const SizedBox(width: 6),
                                 Text(
                                   'DELIVERY FEE',
                                   style: TextStyle(
                                     fontSize: 11,
                                     fontWeight: FontWeight.w800,
                                     letterSpacing: 0.8,
                                     color: colors.primary,
                                   ),
                                 ),
                               ],
                             ),
                             const SizedBox(height: 6),
                             TextField(
                               controller: _feeController,
                               keyboardType: const TextInputType.numberWithOptions(
                                   decimal: true),
                               textInputAction: TextInputAction.done,
                               onTap: () => TouchKeyboardScope.openFor(
                                 modalCtx,
                                 _feeController,
                                 label: 'Delivery Fee',
                                 initialSymbols: true,
                               ),
                               onSubmitted: (_) => _onSave(),
                               style: TextStyle(
                                 fontSize: 15,
                                 fontWeight: FontWeight.w700,
                                 color: colors.textPrimary,
                               ),
                               decoration: InputDecoration(
                                 hintText: '0.00',
                                 suffixIcon: TouchKeyboardSuffixButton(
                                   textController: _feeController,
                                   label: 'Delivery Fee',
                                   initialSymbols: true,
                                 ),
                                 prefixText: '${AppConstants.currencySymbol} ',
                                 prefixStyle: TextStyle(
                                   color: colors.primary,
                                   fontWeight: FontWeight.bold,
                                   fontSize: 15,
                                 ),
                                 filled: true,
                                 fillColor: colors.surfaceSubtle,
                                 border: OutlineInputBorder(
                                   borderRadius: BorderRadius.circular(14),
                                   borderSide: BorderSide(color: colors.border),
                                 ),
                                 enabledBorder: OutlineInputBorder(
                                   borderRadius: BorderRadius.circular(14),
                                   borderSide: BorderSide(color: colors.border),
                                 ),
                                 focusedBorder: OutlineInputBorder(
                                   borderRadius: BorderRadius.circular(14),
                                   borderSide:
                                       BorderSide(color: colors.primary, width: 2),
                                 ),
                               ),
                             ),
                           ],
                         ),
                      ],
                    ),
                  ),
                ),

                // Footer Actions
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    border: Border(top: BorderSide(color: colors.border)),
                  ),
                  child: Row(
                    children: [
                      if (widget.pos.customerName != 'Walk-in Customer' ||
                          (widget.pos.customerPhone ?? '').trim().isNotEmpty ||
                          (widget.pos.deliveryAddress ?? '').trim().isNotEmpty) ...[
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.red,
                            side: BorderSide(color: Colors.red.withValues(alpha: 0.4)),
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: () {
                            widget.pos.clearCustomer(includeDeliveryDetails: true);
                            Navigator.pop(context);
                          },
                          icon: const Icon(Icons.close_rounded, size: 18),
                          label: const Text(
                            'Clear',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: colors.textSecondary,
                            side: BorderSide(color: colors.border),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: () => Navigator.pop(context),
                          child: const Text(
                            'Cancel',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: colors.primary,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _onSave,
                          icon: const Icon(Icons.check_rounded, size: 20),
                          label: const Text(
                            'Confirm Delivery',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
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
            ),
          ),
        ),
      ),
    );
  }
}
