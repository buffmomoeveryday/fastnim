import fastnim/orm

model Product:
  name:
    CharField()

type ProductQuery = object
  name: Option[string]

filterSet ProductFilters, Product:
  query: ProductQuery
  name:
    lookup: fuzzy
