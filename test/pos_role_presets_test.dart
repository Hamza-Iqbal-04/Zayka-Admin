import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/Permissions.dart';
import 'package:mdd/main.dart';

void main() {
  group('UserScopeService POS/KDS role presets', () {
    test('cashier role aliases normalize to cashier and enable POS-only mode', () {
      for (final rawRole in [
        'cashier',
        'pos_user',
        'POS User',
        'pos-user',
        'pos_operator',
        'pos_cashier',
        'POS Cashier',
      ]) {
        final scope = UserScopeService();
        scope.setRoleAndPermissionsForTesting(
          role: rawRole,
          permissions: {Permissions.canManagePOS: true},
        );
        expect(scope.role, 'cashier', reason: 'rawRole=$rawRole');
        expect(scope.isPosOnlyUser, isTrue, reason: 'rawRole=$rawRole');
        expect(scope.isKitchenOnlyUser, isFalse, reason: 'rawRole=$rawRole');
      }
    });

    test('cashier loses POS-only kiosk status if admin permissions are present', () {
      final scope = UserScopeService();
      scope.setRoleAndPermissionsForTesting(
        role: 'cashier',
        permissions: {
          Permissions.canManagePOS: true,
          Permissions.canViewDashboard: true,
        },
      );
      expect(scope.role, 'cashier');
      expect(scope.isPosOnlyUser, isFalse);
    });

    test('chef role aliases normalize to chef and enable KDS-only mode', () {
      for (final rawRole in [
        'chef',
        'kitchen',
        'kitchen_staff',
        'kitchenstaff',
      ]) {
        final scope = UserScopeService();
        scope.setRoleAndPermissionsForTesting(
          role: rawRole,
          permissions: {Permissions.canViewKitchenDisplay: true},
        );
        expect(scope.role, 'chef', reason: 'rawRole=$rawRole');
        expect(scope.isKitchenOnlyUser, isTrue, reason: 'rawRole=$rawRole');
        expect(scope.isPosOnlyUser, isFalse, reason: 'rawRole=$rawRole');
      }
    });

    test('branch_admin and super_admin are never treated as POS-only or KDS-only', () {
      final branchAdmin = UserScopeService()
        ..setRoleAndPermissionsForTesting(
          role: 'branch_admin',
          permissions: {Permissions.canManagePOS: true},
        );
      expect(branchAdmin.isPosOnlyUser, isFalse);
      expect(branchAdmin.isKitchenOnlyUser, isFalse);

      final superAdmin = UserScopeService()
        ..setRoleAndPermissionsForTesting(
          role: 'super_admin',
          permissions: {Permissions.canManagePOS: true},
        );
      expect(superAdmin.isPosOnlyUser, isFalse);
      expect(superAdmin.isKitchenOnlyUser, isFalse);
    });

    test('generic staff with only POS or only KDS permission resolves to single kiosk mode', () {
      final posStaff = UserScopeService()
        ..setRoleAndPermissionsForTesting(
          role: 'staff',
          permissions: {Permissions.canManagePOS: true},
        );
      expect(posStaff.isPosOnlyUser, isTrue);
      expect(posStaff.isKitchenOnlyUser, isFalse);

      final kdsStaff = UserScopeService()
        ..setRoleAndPermissionsForTesting(
          role: 'staff',
          permissions: {Permissions.canViewKitchenDisplay: true},
        );
      expect(kdsStaff.isKitchenOnlyUser, isTrue);
      expect(kdsStaff.isPosOnlyUser, isFalse);
    });
  });

  test(
      'POS User and extended cashier role variants grant POS access even when legacy permissions are absent',
      () {
    for (final rawRole in [
      'POS User',
      'pos_user',
      'pos_operator',
      'pos_cashier',
      'pos_staff',
      'POS Staff',
      'cashier_staff',
      'counter',
      'counter_staff',
      'pos',
    ]) {
      final scope = UserScopeService()
        ..setRoleAndPermissionsForTesting(role: rawRole, permissions: {});

      expect(scope.role, 'cashier', reason: 'rawRole=$rawRole');
      expect(scope.can(Permissions.canManagePOS), isTrue,
          reason: 'rawRole=$rawRole');
      expect(scope.isPosOnlyUser, isTrue, reason: 'rawRole=$rawRole');
    }
  });
}
