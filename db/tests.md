# Проверка FoodExpress

6 декабря 2026 года. PostgreSQL 18.3 (PGlite), роль `inspector` через `SET ROLE`. Проверки прошли при установке из SQL и после восстановления архива через SQL, подготовленный `pg_restore` 18.6. Подключение по TCP не проверялось.

| Тикет | Результат |
| --- | --- |
| FOOD-101 | 12 таблиц, 8 enum, 16 FK. Отзыв на посторонний объект отклонён. |
| FOOD-102 | `insert_test_data(10)`: по 10 клиентов, курьеров, категорий и ресторанов, по 50 адресов, блюд, заказов, платежей и отзывов, 40 связей адресов, 50 позиций, 60 выплат. После повтора — 100 заказов и 120 выплат. При 151 доставке применённый коэффициент 0,1, коэффициент следующего месяца 0,2. |
| FOOD-103 | После двух вызовов очистки все таблицы пусты. Генератор снова работает. |
| FOOD-104 | Блюдо добавилось. Несуществующие ресторан и категория дали `23503`, цена −0,001 дала `23514`. |
| FOOD-105 | Среднее оценок 3, 4 и 5 равно 4. После удаления тройки — 4,5. Перенос отзыва пересчитал два рейтинга. Без отзывов рейтинг равен NULL. |
| FOOD-106 | 20 ресторанов после двух наборов. Суммы сверены с доставленными заказами, лучший клиент указан логином. |
| FOOD-107 | Два расчёта дали по одной выплате за текущий месяц на курьера. Проверены пороги 150/151, 250/251, 500/501 и коэффициент уволенного курьера. |
| FOOD-108 | Шесть месяцев подряд, включая месяцы без доставок. Суммы, разница комиссий и прибыль сошлись. |
| FOOD-109 | Под `inspector` выполнены процедуры, отчёты и запросы к системным каталогам. |
| FOOD-110 | Архив `pg_dump -Fc` 18.3 содержит схему. После восстановления и выдачи прав проверки прошли повторно. |

## Восстановление

Выполнить из корня репозитория в отдельной учебной базе. Нужен `pg_restore` версии 18 или новее.

```sh
createdb foodexpress
psql -X -v ON_ERROR_STOP=1 -d foodexpress \
  -c 'CREATE SCHEMA IF NOT EXISTS exts; CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA exts;'
pg_restore --exit-on-error --no-owner --no-acl -d foodexpress db/foodexpress_gorbunov.backup
psql -X -v ON_ERROR_STOP=1 -d foodexpress -f db/schema/grants.sql
psql -X -v ON_ERROR_STOP=1 -h localhost -U inspector -d foodexpress
```

```sql
SET search_path = gorbunov_food, pg_catalog;
CALL insert_test_data(10);
SELECT count(*) FROM "order";       -- 50
SELECT count(*) FROM courier_pay;   -- 60
CALL insert_test_data(10);
SELECT count(*) FROM "order";       -- 100
SELECT * FROM get_statistic();      -- 20 ресторанов
CALL courier_salary();
SELECT * FROM how_much_money;
CALL erase_test_data();
SELECT count(*) FROM "order";       -- 0
```
