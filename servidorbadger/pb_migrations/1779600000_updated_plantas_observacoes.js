/// <reference path="../pb_data/types.d.ts" />
// v33 (app) — campo Observações (opcional) na planta.
// Adiciona field text `observacoes` (não required) na collection plantas.
// O app envia no push (create/update) e lê no pull; linhas antigas nascem NULL.
migrate((app) => {
  const collection = app.findCollectionByNameOrId("pbc_114875327")

  // add field
  collection.fields.addAt(collection.fields.length, new Field({
    "autogeneratePattern": "",
    "hidden": false,
    "id": "text8845000004",
    "max": 0,
    "min": 0,
    "name": "observacoes",
    "pattern": "",
    "presentable": false,
    "primaryKey": false,
    "required": false,
    "system": false,
    "type": "text"
  }))

  return app.save(collection)
}, (app) => {
  const collection = app.findCollectionByNameOrId("pbc_114875327")

  // remove field
  collection.fields.removeById("text8845000004")

  return app.save(collection)
})
