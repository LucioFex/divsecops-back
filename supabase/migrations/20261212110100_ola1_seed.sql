-- Catálogo inicial de Ficha (10 productos) y 2 cupones. Precios de ejemplo en centavos de peso.
insert into public.products (name, description, category, price_cents, stock, image_path) values
  ('Consola de 16 bits restaurada', 'Carcasa limpia, capacitores nuevos y dos joysticks. Probada con 20 cartuchos.', 'consolas', 24900000, 3, 'consola-16-bits.webp'),
  ('Consola de 32 bits con lectora nueva', 'Lectora óptica cambiada y calibrada. Incluye un control y cable AV.', 'consolas', 28900000, 2, 'consola-32-bits.webp'),
  ('Consola de 64 bits con cuatro puertos', 'Cuatro puertos de control revisados. Queda una sola.', 'consolas', 31900000, 1, 'consola-64-bits.webp'),
  ('Portátil de 8 bits retroiluminada', 'Pantalla nueva con luz de fondo y batería recargable por USB-C.', 'portatiles', 15900000, 4, 'portatil-8-bits.webp'),
  ('Bartop arcade de dos jugadores', 'Mueble de madera, dos palancas, doce botones y pantalla de 19 pulgadas.', 'arcade', 89900000, 1, 'bartop-arcade.webp'),
  ('Joystick arcade de palanca y ocho botones', 'Palanca de microswitch y botones cóncavos. Conecta por USB.', 'arcade', 12900000, 6, 'joystick-arcade.webp'),
  ('Control inalámbrico estilo clásico', 'Cruceta firme, receptor de 2,4 GHz y 20 horas de batería.', 'controles', 3900000, 12, 'control-inalambrico.webp'),
  ('Monitor CRT de 14 pulgadas', 'Tubo revisado y geometría ajustada. Entrada RGB y compuesto.', 'accesorios', 18900000, 0, 'monitor-crt-14.webp'),
  ('Auriculares cerrados con micrófono', 'Almohadillas nuevas y cable desmontable de 3,5 mm.', 'accesorios', 6900000, 8, 'auriculares-cerrados.webp'),
  ('Teclado mecánico 60 %', 'Switches lubricados, teclas de PBT y cable USB-C trenzado.', 'accesorios', 9900000, 5, 'teclado-60.webp');

insert into public.coupons (code, percent_off, max_uses, expires_at) values
  ('PICA10', 10, 500, '2026-12-13 03:00:00+00'),
  ('FICHA25', 25, 20, '2026-12-13 03:00:00+00');
