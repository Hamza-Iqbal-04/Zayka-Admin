import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/Permissions.dart';
import 'package:mdd/services/inventory/bulk_import_service.dart';

void main() {
  group('StaffImportPermissions', () {
    test('normalizes spreadsheet role aliases consistently', () {
      expect(StaffImportPermissions.normalizeRole('Cook'), 'cook');
      expect(StaffImportPermissions.normalizeRole('Kitchen Staff'), 'chef');
      expect(StaffImportPermissions.normalizeRole('Kitchen Helper'), 'kitchen_helper');
      expect(StaffImportPermissions.normalizeRole('Branch Manager'), 'branch_admin');
      expect(StaffImportPermissions.normalizeRole('Store Supervisor'), 'supervisor');
      expect(StaffImportPermissions.normalizeRole('Team Leader'), 'team_leader');
      expect(StaffImportPermissions.normalizeRole('POS Cashier'), 'cashier');
      expect(StaffImportPermissions.normalizeRole(''), 'staff');
    });

    test('cook, chef, and kitchen_helper get KDS permission by default', () {
      for (final role in ['cook', 'Cook', 'chef', 'kitchen_helper', 'Kitchen Staff']) {
        final perms = StaffImportPermissions.defaultPermissionsForRole(role);
        expect(perms[Permissions.canViewKitchenDisplay], isTrue, reason: role);
        expect(perms[Permissions.canManagePOS], isFalse, reason: role);
        expect(perms[Permissions.canManageSettings], isFalse, reason: role);
      }
    });

    test('cashier gets POS permission only by default', () {
      final perms = StaffImportPermissions.defaultPermissionsForRole('Cashier');
      expect(perms[Permissions.canManagePOS], isTrue);
      expect(perms[Permissions.canViewKitchenDisplay], isFalse);
      expect(perms[Permissions.canManageStaff], isFalse);
    });

    test('manager and supervisor get matching operational permissions', () {
      final mgr = StaffImportPermissions.defaultPermissionsForRole('manager');
      expect(mgr[Permissions.canViewDashboard], isTrue);
      expect(mgr[Permissions.canManagePOS], isTrue);
      expect(mgr[Permissions.canViewKitchenDisplay], isTrue);
      expect(mgr[Permissions.canManageOrders], isTrue);
      expect(mgr[Permissions.canManageInventory], isTrue);
      expect(mgr[Permissions.canManagePurchases], isTrue);
      expect(mgr[Permissions.canManageRiders], isTrue);
      expect(mgr[Permissions.canManageAttendance], isTrue);
      expect(mgr[Permissions.canManageSettings], isFalse);

      final sup = StaffImportPermissions.defaultPermissionsForRole('Store Supervisor');
      expect(sup[Permissions.canViewDashboard], isTrue);
      expect(sup[Permissions.canManagePOS], isTrue);
      expect(sup[Permissions.canViewKitchenDisplay], isTrue);
      expect(sup[Permissions.canManageOrders], isTrue);
      expect(sup[Permissions.canManageAttendance], isTrue);
      expect(sup[Permissions.canManageInventory], isFalse);
    });

    test('branch_admin gets all permissions except settings and payroll', () {
      final perms = StaffImportPermissions.defaultPermissionsForRole('Branch Manager');
      expect(perms[Permissions.canManageSettings], isFalse);
      expect(perms[Permissions.canManagePayroll], isFalse);
      expect(perms[Permissions.canManageStaff], isTrue);
      expect(perms[Permissions.canManagePOS], isTrue);
      expect(perms[Permissions.canViewKitchenDisplay], isTrue);
    });

    test('hasAnyGrantedPermission distinguishes empty vs customized maps', () {
      expect(StaffImportPermissions.hasAnyGrantedPermission(null), isFalse);
      expect(StaffImportPermissions.hasAnyGrantedPermission({}), isFalse);
      expect(
        StaffImportPermissions.hasAnyGrantedPermission({'canManagePOS': false}),
        isFalse,
      );
      expect(
        StaffImportPermissions.hasAnyGrantedPermission({'canManagePOS': true}),
        isTrue,
      );
    });
  });
}
