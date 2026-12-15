/// An in-memory copy of one spreadsheet tab, limited to what the sync needs:
/// cell values in columns A–F, merged ranges, row background colours and
/// the hidden expense-id tag on each row.
///
/// [apply] mirrors how Google Sheets carries out the same [SheetEdit]s, so
/// after sending a batch the app updates its copy instead of downloading the
/// tab again, and tests use it as the fake Google Sheets.
class GridTab {
  GridTab({
    required this.sheetId,
    required this.title,
    required List<List<Object?>> rows,
    List<GridMerge>? merges,
    Map<int, String>? rowTags,
    Map<int, String>? rowColors,
    this.index = 0,
  })  : rows = [for (final r in rows) _padded(r)],
        merges = merges ?? [],
        rowTags = rowTags ?? {},
        rowColors = rowColors ?? {};

  static const int columns = 6; // A..F (F: Category, in the app's sheet)

  final int sheetId;
  final String title;
  final int index;

  /// Row 0 is the header. Each row has exactly [columns] cells.
  final List<List<Object?>> rows;
  final List<GridMerge> merges;

  /// Row index -> expense id, from the row's developer metadata.
  final Map<int, String> rowTags;

  /// Row index -> background colour as `#RRGGBB`, where known.
  final Map<int, String> rowColors;

  static List<Object?> _padded(List<Object?> row) =>
      [for (var c = 0; c < columns; c++) c < row.length ? row[c] : null];

  GridTab copy({String? title, int? sheetId, int? index}) => GridTab(
        sheetId: sheetId ?? this.sheetId,
        title: title ?? this.title,
        index: index ?? this.index,
        rows: [for (final r in rows) List.of(r)],
        merges: List.of(merges),
        rowTags: Map.of(rowTags),
        rowColors: Map.of(rowColors),
      );

  Object? cell(int row, int col) => row < rows.length && col < rows[row].length ? rows[row][col] : null;

  String? text(int row, int col) {
    final v = cell(row, col);
    if (v == null) return null;
    final s = v is double && v == v.roundToDouble() ? v.toInt().toString() : '$v';
    return s.trim().isEmpty ? null : s;
  }

  /// Applies [edits] in order. Throws [StateError] where Google Sheets would
  /// reject the request, so planner bugs fail loudly in tests.
  void apply(List<SheetEdit> edits) {
    for (final edit in edits) {
      // Spreadsheet-wide, like the API's request.
      if (edit is UntagAll) {
        rowTags.clear();
        continue;
      }
      if (edit.sheetId != sheetId) continue;
      switch (edit) {
        case InsertRows():
          _insertRows(edit.at, edit.count);
        case DeleteRows():
          _deleteRows(edit.start, edit.end);
        case SetValues():
          _ensureRows(edit.row + edit.values.length);
          for (var r = 0; r < edit.values.length; r++) {
            for (var c = 0; c < edit.values[r].length; c++) {
              rows[edit.row + r][edit.col + c] = edit.values[r][c];
            }
          }
        case MergeCells():
          _merge(edit.range);
        case UnmergeCells():
          // Google unmerges every merge that lies fully inside the range.
          final hit = merges.where((m) => edit.range.overlaps(m)).toList();
          for (final m in hit) {
            if (!edit.range.contains(m)) {
              throw StateError('Unmerge $edit cuts through merge $m');
            }
          }
          merges.removeWhere(edit.range.contains);
        case SetRowColor():
          for (var r = edit.start; r < edit.end; r++) {
            rowColors[r] = edit.color;
          }
        case TagRow():
          rowTags[edit.row] = edit.expenseId;
        case UntagExpense():
          rowTags.removeWhere((_, id) => id == edit.expenseId);
        case UntagAll():
          rowTags.clear();
        case AddTabCopy():
          break; // Creates another tab; see [GridWorkbook].
      }
    }
  }

  void _ensureRows(int count) {
    while (rows.length < count) {
      rows.add(List.filled(columns, null));
    }
  }

  void _insertRows(int at, int count) {
    if (at < 1) throw StateError('Cannot insert above the header');
    _ensureRows(at);
    for (var i = 0; i < count; i++) {
      rows.insert(at, List.filled(columns, null));
    }
    for (var i = 0; i < merges.length; i++) {
      final m = merges[i];
      if (m.startRow >= at) {
        merges[i] = m.shift(count);
      } else if (m.endRow > at) {
        // Inserting strictly inside a merge widens it, as Sheets does.
        merges[i] = m.withRows(m.startRow, m.endRow + count);
      }
    }
    _shiftKeys(rowTags, at, count);
    _shiftKeys(rowColors, at, count);
    // A new row takes the colour of the row it inherits from.
    final source = rowColors[at - 1] ?? rowColors[at + count];
    if (source != null) {
      for (var r = at; r < at + count; r++) {
        rowColors[r] = source;
      }
    }
  }

  void _deleteRows(int start, int end) {
    if (start < 1 || end > rows.length || start >= end) {
      throw StateError('Bad delete range $start..$end of ${rows.length}');
    }
    rows.removeRange(start, end);
    final count = end - start;
    int mapRow(int r) => r < start ? r : r - count;
    final kept = <GridMerge>[];
    for (final m in merges) {
      // The merge keeps whichever of its rows survive, renumbered.
      final surviving = [
        for (var r = m.startRow; r < m.endRow; r++)
          if (r < start || r >= end) mapRow(r),
      ];
      if (surviving.isEmpty) continue;
      final shrunk = m.withRows(surviving.first, surviving.last + 1);
      // A merge reduced to a single cell is no merge at all.
      if (shrunk.rowCount * shrunk.colCount > 1) kept.add(shrunk);
    }
    merges
      ..clear()
      ..addAll(kept);
    rowTags.removeWhere((r, _) => r >= start && r < end);
    rowColors.removeWhere((r, _) => r >= start && r < end);
    _shiftKeys(rowTags, end, -count);
    _shiftKeys(rowColors, end, -count);
  }

  void _merge(GridRange range) {
    if (range.rowCount < 1 || range.colCount < 1) throw StateError('Empty merge $range');
    for (final m in merges) {
      if (m.overlaps(range)) throw StateError('Merge $range overlaps existing $m');
    }
    _ensureRows(range.endRow);
    // MERGE_ALL keeps only the top-left value.
    for (var r = range.startRow; r < range.endRow; r++) {
      for (var c = range.startCol; c < range.endCol; c++) {
        if (r != range.startRow || c != range.startCol) rows[r][c] = null;
      }
    }
    merges.add(range);
  }

  static void _shiftKeys<T>(Map<int, T> map, int from, int by) {
    final moved = <int, T>{};
    map.removeWhere((r, v) {
      if (r >= from) {
        moved[r + by] = v;
        return true;
      }
      return false;
    });
    map.addAll(moved);
  }
}

/// Half-open rectangle: rows [startRow, endRow), columns [startCol, endCol).
class GridRange {
  const GridRange(this.startRow, this.endRow, this.startCol, this.endCol);

  final int startRow;
  final int endRow;
  final int startCol;
  final int endCol;

  int get rowCount => endRow - startRow;
  int get colCount => endCol - startCol;

  bool overlaps(GridRange o) =>
      startRow < o.endRow && o.startRow < endRow && startCol < o.endCol && o.startCol < endCol;

  bool contains(GridRange o) =>
      o.startRow >= startRow && o.endRow <= endRow && o.startCol >= startCol && o.endCol <= endCol;

  GridRange shift(int by) => GridRange(startRow + by, endRow + by, startCol, endCol);

  GridRange withRows(int start, int end) => GridRange(start, end, startCol, endCol);

  @override
  bool operator ==(Object other) =>
      other is GridRange &&
      other.startRow == startRow &&
      other.endRow == endRow &&
      other.startCol == startCol &&
      other.endCol == endCol;

  @override
  int get hashCode => Object.hash(startRow, endRow, startCol, endCol);

  @override
  String toString() => 'R$startRow-${endRow - 1}C$startCol-${endCol - 1}';
}

typedef GridMerge = GridRange;

/// One change to a spreadsheet, at the level the sync reasons about. The
/// Google implementation turns each into a `batchUpdate` request.
sealed class SheetEdit {
  const SheetEdit(this.sheetId);

  final int sheetId;
}

/// Inserts empty rows that copy the formatting of the row above
/// ([inheritFromBefore]) or below.
final class InsertRows extends SheetEdit {
  const InsertRows(super.sheetId, this.at, {this.count = 1, this.inheritFromBefore = true});

  final int at;
  final int count;
  final bool inheritFromBefore;

  @override
  String toString() => 'InsertRows($at x$count, before=$inheritFromBefore)';
}

final class DeleteRows extends SheetEdit {
  const DeleteRows(super.sheetId, this.start, this.end);

  final int start;
  final int end;

  @override
  String toString() => 'DeleteRows($start..$end)';
}

/// Writes a rectangle of values starting at ([row], [col]); `null` clears.
final class SetValues extends SheetEdit {
  const SetValues(super.sheetId, this.row, this.col, this.values);

  final int row;
  final int col;
  final List<List<Object?>> values;

  @override
  String toString() => 'SetValues(r$row c$col $values)';
}

final class MergeCells extends SheetEdit {
  const MergeCells(super.sheetId, this.range);

  final GridRange range;

  @override
  String toString() => 'Merge($range)';
}

final class UnmergeCells extends SheetEdit {
  const UnmergeCells(super.sheetId, this.range);

  final GridRange range;

  @override
  String toString() => 'Unmerge($range)';
}

/// Background colour for columns A–F of rows [start, end).
final class SetRowColor extends SheetEdit {
  const SetRowColor(super.sheetId, this.start, this.end, this.color);

  final int start;
  final int end;

  /// `#RRGGBB`.
  final String color;

  @override
  String toString() => 'SetRowColor($start..$end $color)';
}

/// Attaches the hidden expense id to a row (Sheets developer metadata,
/// which moves with the row when rows are inserted or deleted above it).
final class TagRow extends SheetEdit {
  const TagRow(super.sheetId, this.row, this.expenseId);

  final int row;
  final String expenseId;

  @override
  String toString() => 'TagRow($row #$expenseId)';
}

/// Removes every expense tag in the whole spreadsheet ([sheetId] is any
/// tab of it; the request is not tab-specific).
final class UntagAll extends SheetEdit {
  const UntagAll(super.sheetId);

  @override
  String toString() => 'UntagAll';
}

/// Removes an expense's tag wherever it is.
final class UntagExpense extends SheetEdit {
  const UntagExpense(super.sheetId, this.expenseId);

  final String expenseId;

  @override
  String toString() => 'Untag(#$expenseId)';
}

/// Creates tab [title] as a copy of tab [sheetId] (keeping column widths and
/// fonts) with id [newSheetId], placed at [index]. The planner deletes the
/// copied data rows in the same batch.
final class AddTabCopy extends SheetEdit {
  const AddTabCopy(super.sheetId, {required this.newSheetId, required this.title, required this.index});

  final int newSheetId;
  final String title;
  final int index;

  @override
  String toString() => 'AddTabCopy(from $sheetId -> $newSheetId "$title")';
}

/// Several tabs; applies edits that create tabs as well as edits to them.
class GridWorkbook {
  GridWorkbook(Iterable<GridTab> tabs) : tabs = {for (final t in tabs) t.sheetId: t};

  final Map<int, GridTab> tabs;

  GridTab? byTitle(String title) {
    for (final t in tabs.values) {
      if (t.title == title) return t;
    }
    return null;
  }

  void apply(List<SheetEdit> edits) {
    for (final edit in edits) {
      if (edit is UntagAll) {
        // Spreadsheet-wide, like the API's deleteDeveloperMetadata.
        for (final tab in tabs.values) {
          tab.rowTags.clear();
        }
      } else if (edit is AddTabCopy) {
        final source = tabs[edit.sheetId];
        if (source == null) throw StateError('No tab ${edit.sheetId} to copy');
        if (byTitle(edit.title) != null) throw StateError('Tab "${edit.title}" exists');
        // Copies everything, tags included, as duplicateSheet does; the
        // planner's follow-up DeleteRows removes the copied rows and tags.
        tabs[edit.newSheetId] = source.copy(sheetId: edit.newSheetId, title: edit.title, index: edit.index);
      } else {
        final tab = tabs[edit.sheetId];
        if (tab == null) throw StateError('No tab ${edit.sheetId}');
        tab.apply([edit]);
      }
    }
  }
}
