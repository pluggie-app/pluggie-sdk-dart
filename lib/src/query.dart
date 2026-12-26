/// The list query: filters, sort, paging and field selection for a collection.
library;

/// A filter operator the Delivery API understands.
enum FilterOp {
  /// Equal (also the default when no operator is given).
  eq,

  /// Not equal.
  ne,

  /// Not equal, or not set.
  neOrUnset,

  /// Text contains.
  contains,

  /// Text starts with.
  startsWith,

  /// Greater than.
  gt,

  /// Greater than or equal.
  gte,

  /// Less than.
  lt,

  /// Less than or equal.
  lte,

  /// Value is one of a list.
  inList('in'),

  /// Value is none of a list.
  notIn('nin'),

  /// A list field has the value.
  has,

  /// A list field has any of the values.
  hasAny,

  /// A list field has all of the values.
  hasAll,

  /// The field is set (true) or not (false).
  exists,

  /// A point is near a place: `lat,lng,radiusMeters`.
  near,

  /// A point is inside a box: `south,west,north,east`.
  inBox;

  const FilterOp([String? wire]) : _wire = wire;

  final String? _wire;

  /// The operator as the API spells it.
  String get wire => _wire ?? name;
}

/// One condition on a field.
final class Filter {
  /// A filter with an explicit [op]. A list [value] is sent comma-separated.
  const Filter(this.field, this.op, this.value);

  /// The field equals [value].
  const Filter.eq(String field, Object value) : this(field, FilterOp.eq, value);

  /// The field is one of [values].
  const Filter.inList(String field, List<Object> values)
      : this(field, FilterOp.inList, values);

  /// The field is set when [isSet] is true, not set otherwise.
  const Filter.exists(String field, {bool isSet = true})
      : this(field, FilterOp.exists, isSet);

  /// The field name.
  final String field;

  /// The operator.
  final FilterOp op;

  /// A string, number, bool, DateTime or a list of them.
  final Object value;

  /// The query key: `field` for equality, `field[op]` otherwise.
  String get key => op == FilterOp.eq ? field : '$field[${op.wire}]';

  /// The query value.
  String get text => _text(value);
}

/// A sort key.
final class Sort {
  /// Sorts by [field], ascending unless [descending].
  const Sort(this.field, {this.descending = false});

  /// The field name.
  final String field;

  /// Whether the order is high to low.
  final bool descending;

  /// `field` or `field:desc`.
  String get text => descending ? '$field:desc' : field;
}

/// Everything `GET /{collection}` takes.
final class ListQuery {
  /// Creates a query; every part is optional.
  const ListQuery({
    this.limit,
    this.offset,
    this.cursor,
    this.sort = const [],
    this.select = const [],
    this.expand = const [],
    this.include = const [],
    this.search,
    this.locale,
    this.filters = const [],
  });

  /// Entries per page (the service allows up to 500).
  final int? limit;

  /// Entries to skip; prefer [cursor] for deep paging.
  final int? offset;

  /// The `nextCursor` of the previous [Page].
  final String? cursor;

  /// Sort keys, first wins.
  final List<Sort> sort;

  /// Fields to return; empty means all.
  final List<String> select;

  /// Relations to expand.
  final List<String> expand;

  /// Extra parts to include.
  final List<String> include;

  /// Full-text search.
  final String? search;

  /// The language to read localized fields in.
  final String? locale;

  /// Conditions, all of which must hold.
  final List<Filter> filters;

  /// The same query pointed at another page.
  ListQuery withCursor(String next) => ListQuery(
        limit: limit,
        offset: null,
        cursor: next,
        sort: sort,
        select: select,
        expand: expand,
        include: include,
        search: search,
        locale: locale,
        filters: filters,
      );

  /// The query string parameters.
  Map<String, String> toParams() => {
        if (limit != null) 'limit': '$limit',
        if (offset != null) 'offset': '$offset',
        if (cursor != null) 'cursor': cursor!,
        if (sort.isNotEmpty) 'sort': sort.map((s) => s.text).join(','),
        if (select.isNotEmpty) 'select': select.join(','),
        if (expand.isNotEmpty) 'expand': expand.join(','),
        if (include.isNotEmpty) 'include': include.join(','),
        if (search != null) 'q': search!,
        if (locale != null) 'locale': locale!,
        for (final f in filters) f.key: f.text,
      };
}

String _text(Object value) {
  if (value is List<Object>) return value.map(_text).join(',');
  if (value is DateTime) return value.toUtc().toIso8601String();
  return value.toString();
}
