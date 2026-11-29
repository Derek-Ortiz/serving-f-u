# Cambios respecto a `squema-1.0.0.sql`

## 1. Compras en línea y en mostrador

| Cambio | Antes | Ahora |
|---|---|---|
| `pedidos.canal` (nuevo) | No se distinguía cómo se hizo la venta; la de mostrador se reconocía porque no tenía anticipo. | `EN_LINEA` (app) o `MOSTRADOR` (venta directa). |
| `pedidos.cliente_id` | Obligatorio: el backend inventa un cliente falso «Venta de mostrador» con correo `.invalid`. | Opcional **solo** en `MOSTRADOR`. Una regla impide pedidos en línea sin cliente. |
| `pedidos.nombre_comprador` (nuevo) | El nombre del comprador sin cuenta se guardaba en `direccion_entrega`. | Columna propia para el comprador de mostrador. |
| `pedidos.tipo_entrega` (nuevo) | Recoger en el local se deducía del flujo (`EN_PROCESO` → `ENTREGADO`). | `DOMICILIO` o `EN_LOCAL` (el diseño tiene "domicilio" y "entrega en local" con fecha). |
| `pedidos.direccion_entrega` | Obligatoria siempre (en mostrador se llenaba con "Venta en mostrador"). | Obligatoria solo si `tipo_entrega = 'DOMICILIO'`. |
| Clasificación automática | — | Un pedido que se crea ya `ENTREGADO` (la venta directa del backend) se marca solo como `MOSTRADOR` y `EN_LOCAL`, aunque el backend aún no envíe el canal. |
| Regla de mostrador | — | Una venta `MOSTRADOR` solo puede estar `ENTREGADO` (o `CANCELADO`), no lleva `ANTICIPO` y su pago nace `CONFIRMADO` (trigger `tg_pagos_segun_canal`). |

## 2. Comentarios pendientes del archivo original

| Comentario en `squema-1.0.0.sql` | Qué se hizo |
|---|---|
| `--- agregar el metodo tarjeta` (pagos.metodo) | `metodo` admite `TARJETA`. El anticipo sigue siendo solo transferencia; tarjeta es para el saldo o la venta de mostrador (terminal en el local) y no exige comprobante. |
| `--- Poner fecha de cuando se modifico el pago` (pedidos.estatus) | **Una fecha por etapa** en `pedidos`, que un trigger llena al cambiar de estatus: `fecha_realizacion` (PENDIENTE), `fecha_por_validar`, `fecha_en_proceso`, `fecha_en_envio`, `fecha_entrega_real` (ENTREGADO) y `fecha_cancelacion` (CANCELADO). Una regla exige la fecha de cada etapa alcanzada. Además, `pedido_historial` guarda cada cambio de estatus (incluidos los reenvíos tras un rechazo) y `fecha_actualizacion` en `pedidos` y `pagos` marca el último cambio de cualquier dato. |
| `--- Checar las validaciones si queda el flujo manual` (pagos) | Validaciones revisadas para los tres canales (sección 1) y reforzadas: `POR_VALIDAR` exige `fecha_comprobante`; `CONFIRMADO`/`RECHAZADO` exigen `fecha_validacion`; solo se rechaza una transferencia, con motivo; el reembolso exige comprobante y fecha juntos, y solo de un pago cobrado. |
| `-- Mismo nombre + unidad + tamaño no se repite…` | Se conserva el índice único `ux_productos_no_duplicados`. |

## 3. Campos que no cuadraban con el backend y el frontend

| Tabla.campo | Problema | Cambio |
|---|---|---|
| `productos.precio_unitario`, `detalle_pedidos.precio_unitario`, `pagos.monto` | `REAL` (punto flotante): pierde centavos al sumar. | `NUMERIC(10,2)` / `NUMERIC(12,2)`: centavos exactos. El backend sigue funcionando igual. |
| `detalle_pedidos.subtotal` (nuevo) | El backend calculaba `cantidad × precio` en cada consulta. | Columna calculada por la base (`GENERATED … STORED`). |
| `clientes.nombre_encargado`, `clientes.direccion_predeterminada` (nuevos) | El registro de cafetería del frontend pide **responsable** y **dirección de entrega**, y la tabla no los guardaba. | Columnas opcionales (el backend actual no las manda todavía). `clientes.nombre` sigue siendo el nombre del negocio. |
| `clientes.correo` | Sin validación de formato (los distribuidores sí la tenían). | Mismo formato que distribuidores y siempre en minúsculas (el backend ya los normaliza). Igual en `distribuidores.correo`. |
| `stock.cantidad_inicial` (nuevo) | La barra de disponibilidad del lote ("quedan 54 de 60") se calculaba sumando pedidos. | Se guarda al registrar el lote (trigger). Si el distribuidor ajusta el stock por encima, sube con él; nunca queda `stock > cantidad_inicial`. |
| `pedidos.fecha_por_validar`, `fecha_en_proceso`, `fecha_en_envio` (nuevos) | La documentación de la API decía: *"La hora de 'En ruta' (paso 3) no se guarda"*, y el paso 2 se sacaba de la fecha de validación del pago. | Cada etapa tiene su columna, llenada por trigger (ver sección 2). En la migración se llenan para los pedidos existentes con las fechas de comprobante y validación del anticipo. |
| `pedidos.fecha_cancelacion` | Podía quedar nula en un pedido cancelado. | Obligatoria cuando `estatus = 'CANCELADO'` (el backend ya la llena). |
| `productos_stock.stock_id` | Un lote podía ligarse a dos productos. | `UNIQUE`: cada lote pertenece a un solo producto (como lo usa el backend). |
| `productos.imagen_url` | Aceptaba texto vacío. | Debe tener contenido. |
| `distribuidores`, `clientes`, `productos` | Sin fecha de alta. | `fecha_registro` / `fecha_creacion`. |
| `CREATE DATABASE propuesta; \c propuesta` | El servidor usa la base `serving`; el backend tenía que quitar esas líneas al vuelo. | Se quitaron: los scripts corren en cualquier base. |

## 4. Reglas nuevas que protegen los datos

- Un pedido `ENTREGADO` o `CANCELADO` ya no puede cambiar de estatus.
- Cada línea del pedido debe ser un producto **del distribuidor del pedido**, y cada lote asignado debe ser
  **de ese producto**.
- `pedido_historial` la escribe solo el trigger: el usuario del backend la puede leer, no modificar.
- `app_backend` ya no puede borrar usuarios, pedidos ni pagos (antes tenía `DELETE` en todas las tablas); solo
  borra productos y lotes que nunca se pidieron, como hace el backend.
- Índices nuevos para lo que más consulta el backend: caducidad de lotes, pedidos por fecha, pagos por estado,
  líneas por producto, lotes por pedido y la bitácora.

## 5. Lo que se conservó a propósito

Para que el backend actual funcione sin cambios:

- `pedidos.fecha_realizacion`, `stock.caducidad` y `productos_stock.fecha_registro` se conservaron como `TIMESTAMP`
  en UTC (sin zona) en esta versión; la migración 005 las pasó a `TIMESTAMPTZ`.
- `cancelado_por` conserva `PROVEEDOR` (el frontend usa la palabra "DISTRIBUIDOR": que la traduzca al mostrar).
- El cobro de mostrador sigue siendo un pago de tipo `FINAL` sin `ANTICIPO`, como lo registra el backend.
- La tabla de enlace `productos_stock` se mantiene (el backend la usa en cada consulta de lotes).
- Los nombres de tablas y columnas existentes no cambiaron.

## 6. Ajustes pendientes en el backend (para aprovechar lo nuevo)

El backend **ya funciona** con esta base tal como está. Para usar los campos nuevos falta:

1. **Modelos**: `Pedido` usa la vista `v_pedidos` (migración 004); agregarle `canal`, `tipo_entrega`, `nombre_comprador`,
   `fecha_por_validar`, `fecha_en_proceso`, `fecha_en_envio`; `cantidad_inicial` (Stock); `nombre_encargado`,
   `direccion_predeterminada` (Cliente), y hacer opcional `Pedido.cliente_id`.
2. **Crear pedidos**: enviar `canal` (`EN_LINEA` en `POST /pedidos`, `MOSTRADOR` en `/pedidos/manual-cobro-unico`)
   y `tipo_entrega`. Hoy la venta directa ya queda como `MOSTRADOR` (la base la reconoce) y todo pedido como `DOMICILIO`.
3. **Venta de mostrador sin cuenta**: dejar `cliente_id` en nulo y usar `nombre_comprador`, en lugar del cliente
   falso «Venta de mostrador». `_armar` debe aceptar pedidos sin cliente.
4. **Tarjeta**: admitir `TARJETA` en `LiquidacionIn` y `PedidoManualCobroUnicoIn`.
5. **Registro de cafetería**: recibir `nombre_encargado` y `direccion_predeterminada` (el frontend ya los pide).
6. **Lotes y seguimiento**: leer `cantidad_inicial` en vez de calcularla, y las fechas de etapa para los pasos del seguimiento.
7. **Despliegue**: resuelto con este repositorio. La base se despliega aparte (ver `README.md`) y el backend
   solo se conecta a ella.

## 7. Ajustes en el frontend

- Teléfono: la BD y el backend aceptan exactamente 10 dígitos; el registro del frontend permite de 10 a 15 y `+`.
- Método de pago: agregar la opción **Tarjeta** al registrar la liquidación y la venta de mostrador.
- Venta de mostrador: el nombre del cliente en texto libre va a `nombre_comprador`.

## Migración 002 · Vender sin stock

- Se quitó `CHECK (stock >= 0)` de la tabla `stock`. Antes la base rechazaba cualquier venta mayor a lo
  disponible; ahora el lote puede quedar en negativo y ese número son las unidades vendidas por surtir.
- Al cancelar un pedido el backend devuelve las unidades y el lote vuelve a subir, igual que antes.
- Se conserva `cantidad_inicial > 0`: un lote nuevo se registra con al menos 1 unidad.
- **Backend:** `reservar_stock` en `app/services/pedidos.py` todavía responde "Stock insuficiente" y solo toma
  lotes con `stock > 0`. Para vender sin stock hay que quitar esa validación y cargar el faltante a un lote
  del producto (por ejemplo, el de caducidad más lejana).

## Migración 003 · Sin canal MANUAL

- `pedidos.canal` solo admite `EN_LINEA` y `MOSTRADOR`: la aplicación no contempla pedidos capturados a mano
  por el distribuidor.
- Si existiera algún pedido `MANUAL`, la migración lo pasa a `EN_LINEA` (seguía el mismo flujo de anticipo y saldo).

## Migración 004 · Pedidos sin columnas opcionales

`pedidos` tenía 11 columnas que solo aplicaban en ciertos casos y unos 15 CHECKs para mantenerlas coherentes.
Se separaron (generalización / especialización) y las fechas de etapa salen de la bitácora:

| Antes (columna de `pedidos`) | Ahora | Columnas |
|---|---|---|
| `cliente_id` | `pedido_cliente` | `cliente_id NOT NULL` |
| `nombre_comprador` | `pedido_sin_cuenta` (solo MOSTRADOR) | `nombre NOT NULL` |
| `direccion_entrega` | `pedido_entrega_domicilio` (solo DOMICILIO) | `direccion NOT NULL` |
| `fecha_entrega_estimada` | `pedido_programacion` (solo EN_LINEA) | `fecha_estimada NOT NULL` |
| `cancelado_por`, `motivo_cancelacion` | `pedido_cancelacion` (solo CANCELADO) | `cancelado_por NOT NULL`, `motivo` |
| `fecha_por_validar` … `fecha_cancelacion` | `pedido_historial` | ya existía; la vista toma la fecha de cada etapa |

- **Reglas:** las llaves compuestas `(pedido_id, canal | tipo_entrega | estatus)` impiden ligar un subtipo al caso
  equivocado. Un trigger diferido (`validar_pedido`) revisa al confirmar que exista el que corresponde: un
  comprador, la dirección si es a domicilio, la fecha estimada desde EN_PROCESO y la cancelación si está cancelado.
- **Única columna opcional que queda:** `pedido_cancelacion.motivo`, que de verdad es opcional (solo el
  distribuidor está obligado a darlo).
- **Mostrador:** ahora se exige también `tipo_entrega = EN_LOCAL`, y una venta de mostrador ya no guarda fecha
  estimada (nace entregada).
- **Vista `v_pedidos`:** devuelve el pedido con las columnas de antes y admite `INSERT`/`UPDATE` (triggers
  `INSTEAD OF`). Sin dirección muestra «Recoge en el local» o «Venta en mostrador».
- **Backend:** solo cambia el modelo `Pedido` para usar la vista (`__tablename__ = "v_pedidos"`). Mientras siga
  usando el cliente genérico «Venta de mostrador», esas ventas quedan en `pedido_cliente`; para usar
  `pedido_sin_cuenta` basta con no enviar `cliente_id` en una venta de mostrador.

## Migración 005 · Todas las fechas con zona horaria

- `pedidos.fecha_realizacion`, `stock.caducidad` y `productos_stock.fecha_registro` pasan de `TIMESTAMP` (UTC por
  convención) a `TIMESTAMPTZ`, como el resto. Los valores se interpretan como UTC: el instante no cambia.
- Ya no depende de la zona horaria de la sesión: comparar o restar estas fechas con las demás es exacto.
- **Backend:** los modelos usan `DateTime(timezone=True)` y el código compara con `datetime.now(UTC)` (ya no
  quita la zona con `replace(tzinfo=None)`).
