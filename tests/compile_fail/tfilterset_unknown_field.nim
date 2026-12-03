import fastnim/orm

model Product:
  name:
    CharField()

type ProductQuery = object
  search: Option[string]

filterSet ProductFilters, Product:
  query: ProductQuery
  search:
    field: missingField
    lookup: icontains
