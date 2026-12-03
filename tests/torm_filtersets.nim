import std/[options, strutils]
import chronos/unittest2/asynctests
import fastnim/orm

model Category:
  slug:
    CharField()

model Publisher:
  slug:
    CharField()

model Author:
  name:
    CharField()

model Book:
  title:
    CharField()
  isbn:
    CharField()
  author:
    ForeignKey(Author)
  category:
    ForeignKey(Category)
  publisher:
    ForeignKey(Publisher)
  language:
    CharField()
  condition:
    CharField()
  sellingPrice:
    DecimalField(maxDigits: 8, decimalPlaces: 2)
  stockQuantity:
    IntegerField()
  pageCount:
    IntegerField()
  isFeatured:
    BooleanField()

type BooksQuery = object
  search: Option[string]
  category: Option[string]
  language: Option[string]
  publisher: Option[string]
  minPrice: Option[float64]
  maxPrice: Option[float64]
  inStock: Option[bool]
  maxPageCount: Option[int]
  minPageCount: Option[int]
  isFeatured: Option[bool]
  sort: Option[string]
  page: Option[int]
  pageSize: Option[int]

proc filterMinPrice(qs: QuerySet[Book], value: float64): QuerySet[Book] =
  qs.filter(sellingPrice >= decimal($value))

proc filterMaxPrice(qs: QuerySet[Book], value: float64): QuerySet[Book] =
  qs.filter(sellingPrice <= decimal($value))

proc filterStock(qs: QuerySet[Book], value: bool): QuerySet[Book] =
  if value:
    qs.filter(stockQuantity > 0)
  else:
    qs.filter(stockQuantity = 0)

filterSet(BookFilters, Book):
  query: BooksQuery
  search:
    fields: ["title", "isbn", "author.name"]
    lookup: icontains
  category:
    field: category.slug
  language:
    lookup: iexact
  publisher:
    field: publisher.slug
  minPrice:
    custom: filterMinPrice
  maxPrice:
    custom: filterMaxPrice
  inStock:
    custom: filterStock
  maxPageCount:
    field: pageCount
    lookup: lte
  minPageCount:
    field: pageCount
    lookup: gte
  isFeatured

suite "ORM FilterSets":
  test "omits absent filters and leaves unrelated query fields alone":
    let qs = BookFilters.apply(Book.objects, BooksQuery(sort: some("title"), page: some(2)))
    check qs.wheres.len == 0
    check withSqlDebug(Book.objects).wheres.len == 0

  test "applies exact, lookup, relation, and OR search filters":
    let query = BooksQuery(
      search: some("nim"),
      category: some("fantasy"),
      language: some("en"),
      publisher: some("orbit"),
      maxPageCount: some(500),
      isFeatured: some(true),
    )
    let qs = BookFilters.apply(Book.objects, query)
    check qs.wheres.len == 6
    check qs.relPaths == @["author", "category", "publisher"]
    check " OR " in qs.wheres[0].sql
    check "LIKE" in qs.wheres[0].sql

  test "runs custom callbacks for prices and boolean filters":
    let query = BooksQuery(minPrice: some(9.5), maxPrice: some(30.0), inStock: some(false))
    let qs = BookFilters.apply(Book.objects, query)
    check qs.wheres.len == 3
    check qs.wheres[0].params[0].s == "9.5"
    check qs.wheres[1].params[0].s == "30.0"
    check qs.wheres[2].params[0].i == 0

  test "skips an empty search string":
    let qs = BookFilters.apply(Book.objects, BooksQuery(search: some("")))
    check qs.wheres.len == 0

  asyncTest "prints SQL when an individual query set opts in":
    let db = await openDatabase(":memory:")
    let meta = modelMeta(Book)
    var columns: seq[string]
    for field in meta.fields:
      columns.add quoteIdent(field.column) & " TEXT"
    discard await db.execute(
      "CREATE TABLE " & quoteIdent(meta.table) & " (" & columns.join(", ") & ")"
    )
    let rows = await Book.objects.withDb(db).filter(title = "visible").debugSql().all()
    check rows.len == 0
    await db.close()
