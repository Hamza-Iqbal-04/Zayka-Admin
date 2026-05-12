import 'package:flutter/material.dart';

/// Prevents Flutter's DropdownButton assertion when async data changes leave a
/// stale selected value or duplicate item values in the options list.
class SafeDropdown {
  const SafeDropdown._();

  static List<DropdownMenuItem<T>> uniqueItems<T>(
    Iterable<DropdownMenuItem<T>> items,
  ) {
    final seen = <T?>{};
    final result = <DropdownMenuItem<T>>[];
    for (final item in items) {
      if (seen.add(item.value)) {
        result.add(item);
      }
    }
    return result;
  }

  static T? value<T>(
    T? selectedValue,
    Iterable<DropdownMenuItem<T>> items, {
    T? fallback,
  }) {
    if (selectedValue == null) {
      if (fallback != null &&
          items.where((item) => item.value == fallback).length == 1) {
        return fallback;
      }
      return null;
    }
    final matchCount =
        items.where((item) => item.value == selectedValue).length;
    if (matchCount == 1) return selectedValue;
    if (fallback != null &&
        items.where((item) => item.value == fallback).length == 1) {
      return fallback;
    }
    return null;
  }

  static T? fallbackValue<T>(Iterable<DropdownMenuItem<T>> items) {
    for (final item in items) {
      if (item.value != null) return item.value;
    }
    return null;
  }
}
