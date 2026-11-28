/// Families of sortable properties, one per row of the Manual Sorting grid.
enum SortCategory {
  color('Color'),
  shape('Shape'),
  material('Material');

  const SortCategory(this.label);

  final String label;
}

/// Everything the firmware can sort, with the single-letter command it
/// expects (`FinalManualModeP2.ino`, `MODE_MANUAL_SORT`).
///
/// Each column of the grid maps to one of the three inline bins:
///
/// | Bin | Color     | Shape        | Material    |
/// |-----|-----------|--------------|-------------|
/// | 1   | Red `R`   | Square `S`   | Paper `P`   |
/// | 2   | Blue `B`  | Triangle `T` | Plastic `L` |
/// | 3   | Green `G` | Circle `C`   | Glass `Z`   |
enum SortItem {
  red('Red', 'R', 1, SortCategory.color),
  blue('Blue', 'B', 2, SortCategory.color),
  green('Green', 'G', 3, SortCategory.color),
  square('Square', 'S', 1, SortCategory.shape),
  triangle('Triangle', 'T', 2, SortCategory.shape),
  circle('Circle', 'C', 3, SortCategory.shape),
  paper('Paper', 'P', 1, SortCategory.material),
  plastic('Plastic', 'L', 2, SortCategory.material),
  glass('Glass', 'Z', 3, SortCategory.material);

  const SortItem(this.label, this.code, this.bin, this.category);

  final String label;

  /// Command letter sent to the ESP32.
  final String code;

  /// Destination bin (1 = nearest … 3 = farthest).
  final int bin;

  final SortCategory category;

  /// Items of [category] ordered by bin.
  static List<SortItem> of(SortCategory category) =>
      values.where((i) => i.category == category).toList(growable: false);

  /// Items that end up in [bin].
  static List<SortItem> inBin(int bin) =>
      values.where((i) => i.bin == bin).toList(growable: false);

  /// Case-insensitive lookup by command letter.
  static SortItem? fromCode(String code) {
    final upper = code.trim().toUpperCase();
    for (final item in values) {
      if (item.code == upper) return item;
    }
    return null;
  }
}
