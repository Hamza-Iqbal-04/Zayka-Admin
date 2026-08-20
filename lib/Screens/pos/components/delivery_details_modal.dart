import 'dart:async';
import 'package:flutter/material.dart';
import '../../../constants.dart';
import '../../../services/pos/customer_address_lookup_service.dart';
import '../../../services/pos/pos_service.dart';
import '../../../theme/app_theme_tokens.dart';

/// Shows a modern, Odoo-grade delivery details dialog with customer phone lookup,
/// saved addresses picker, and automatic Firestore profile synchronization.
void showDeliveryDetailsModal(BuildContext context, PosService pos) {
  showDialog(
    context: context,
    builder: (ctx) => _DeliveryDetailsDialogContent(pos: pos),
  );
}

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
  
  CustomerProfileResult? _foundProfile;
  CustomerSavedAddress? _selectedSavedAddress;
  
  String? _phoneError;
  String? _addressError;

  @override
  void initState() {
    super.initState();
    final initialPhone = widget.pos.customerPhone ?? '';
    final initialName = widget.pos.customerName == 'Walk-in Customer'
        ? ''
        : widget.pos.customerName;

    _phoneController = TextEditingController(text: initialPhone);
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

    if (initialPhone.trim().length >= 4) {
      _performPhoneLookup(initialPhone.trim());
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
    
    final phone = val.trim();
    if (phone.length < 4) {
      if (_foundProfile != null || !_showNewAddressForm) {
        setState(() {
          _foundProfile = null;
          _selectedSavedAddress = null;
          _showNewAddressForm = true;
        });
      }
      return;
    }

    _debounceTimer = Timer(const Duration(milliseconds: 400), () {
      _performPhoneLookup(phone);
    });
  }

  Future<void> _performPhoneLookup(String phone) async {
    if (!mounted || _lookupCancelled) return;
    setState(() => _isSearching = true);

    try {
      final result =
          await CustomerAddressLookupService.instance.findCustomerByPhone(phone);
      if (!mounted || _lookupCancelled) return;

      setState(() {
        _isSearching = false;
        _foundProfile = result;
        
        if (result != null) {
          if (_nameController.text.trim().isEmpty && result.name.isNotEmpty) {
            _nameController.text = result.name;
          }
          if (_emailController.text.trim().isEmpty && (result.email ?? '').isNotEmpty) {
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
                  (a) => a.address.toLowerCase() == currentText
                );
                _selectedSavedAddress = matched;
              } catch (_) {
                _showNewAddressForm = true;
              }
            }
          } else {
            _showNewAddressForm = true;
          }
        } else {
          _showNewAddressForm = true;
        }
      });
    } catch (e) {
      if (mounted && !_lookupCancelled) {
        setState(() => _isSearching = false);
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

  bool _validate() {
    bool isValid = true;
    final phone = _phoneController.text.trim();
    final address = _addressController.text.trim();

    if (phone.isEmpty || phone.length < 4) {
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
    final phone = _phoneController.text.trim();
    final address = _addressController.text.trim();
    final name = _nameController.text.trim().isEmpty
        ? 'Walk-in Customer'
        : _nameController.text.trim();
    final email = _emailController.text.trim().isEmpty
        ? null
        : _emailController.text.trim();
    final fee = double.tryParse(_feeController.text.trim()) ?? 0.0;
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
            child: Column(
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
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: colors.textPrimary,
                          ),
                          onChanged: _onPhoneChanged,
                          decoration: InputDecoration(
                            hintText: '+974 5555 1234',
                            prefixIcon: Icon(Icons.phone_outlined,
                                color: colors.primary, size: 20),
                            suffixIcon: _isSearching
                                ? Padding(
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
                                : (_foundProfile != null
                                    ? const Tooltip(
                                        message: 'Customer matched in database',
                                        child: Icon(Icons.check_circle_rounded,
                                            color: Colors.green, size: 20),
                                      )
                                    : null),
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
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: colors.textPrimary,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'Full Name',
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
                                    TextField(
                                      controller: _emailController,
                                      keyboardType: TextInputType.emailAddress,
                                      textInputAction: TextInputAction.next,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: colors.textPrimary,
                                      ),
                                      decoration: InputDecoration(
                                        hintText: 'customer@example.com',
                                        prefixIcon: Icon(Icons.email_outlined,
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

                              // Building / Suite Field & Delivery Fee Row
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: Column(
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
                                        TextField(
                                          controller: _suiteController,
                                          textInputAction: TextInputAction.next,
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: colors.textPrimary,
                                          ),
                                          decoration: InputDecoration(
                                            hintText: 'Bldg 12, Apt 4B',
                                            prefixIcon: Icon(Icons.apartment_outlined,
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
                                              borderSide:
                                                  BorderSide(color: colors.primary, width: 2),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    flex: 2,
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'DELIVERY FEE',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 0.8,
                                            color: colors.textMuted,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        TextField(
                                          controller: _feeController,
                                          keyboardType: const TextInputType.numberWithOptions(
                                              decimal: true),
                                          textInputAction: TextInputAction.done,
                                          onSubmitted: (_) => _onSave(),
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: colors.textPrimary,
                                          ),
                                          decoration: InputDecoration(
                                            hintText: '0.00',
                                            prefixText: '${AppConstants.currencySymbol} ',
                                            prefixStyle: TextStyle(
                                              color: colors.primary,
                                              fontWeight: FontWeight.bold,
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
    );
  }
}
