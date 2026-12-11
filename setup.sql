-- =====================================================================
-- AutoRent DB: автокөлік жалға беру орталығының базасы (PostgreSQL)
-- 7 кесте, 1 көрініс, 1 материалдандырылған көрініс, 2 процедура, 3 триггер
-- Іске қосу: pgAdmin -> autorent базасы -> Query Tool -> осы файлды ашып F5
-- =====================================================================

DROP MATERIALIZED VIEW IF EXISTS mv_monthly_rental_revenue;
DROP VIEW IF EXISTS v_rental_summary;
DROP TABLE IF EXISTS audit_log, payments, rentals, cars, car_categories, employees, clients CASCADE;

-- ---------- 1. Кестелер ----------
CREATE TABLE clients (
    client_id       INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name       VARCHAR(100) NOT NULL,
    phone           VARCHAR(20)  NOT NULL UNIQUE,
    driver_license  VARCHAR(20)  NOT NULL UNIQUE,
    birth_date      DATE
);

CREATE TABLE employees (
    employee_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    full_name   VARCHAR(100) NOT NULL,
    role        VARCHAR(20)  NOT NULL CHECK (role IN ('manager','fleet_admin','accountant')),
    is_active   BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE car_categories (
    category_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name           VARCHAR(50) NOT NULL UNIQUE,
    daily_rate     NUMERIC(10,2) NOT NULL CHECK (daily_rate > 0),
    deposit_amount NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (deposit_amount >= 0)
);

CREATE TABLE cars (
    car_id       INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    category_id  INT NOT NULL REFERENCES car_categories(category_id),
    brand        VARCHAR(40) NOT NULL,
    model        VARCHAR(40) NOT NULL,
    vin          CHAR(17) NOT NULL UNIQUE,
    plate_number VARCHAR(15) NOT NULL UNIQUE,
    year         INT NOT NULL CHECK (year BETWEEN 2000 AND 2030),
    status       VARCHAR(20) NOT NULL DEFAULT 'available'
                 CHECK (status IN ('available','rented','maintenance'))
);

CREATE TABLE rentals (
    rental_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    client_id    INT NOT NULL REFERENCES clients(client_id),
    car_id       INT NOT NULL REFERENCES cars(car_id),
    manager_id   INT NOT NULL REFERENCES employees(employee_id),
    start_date   DATE NOT NULL,
    end_date     DATE NOT NULL,
    daily_price  NUMERIC(10,2) NOT NULL CHECK (daily_price > 0),
    total_amount NUMERIC(12,2) NOT NULL CHECK (total_amount >= 0),
    status       VARCHAR(20) NOT NULL DEFAULT 'active'
                 CHECK (status IN ('active','completed','cancelled')),
    CHECK (end_date >= start_date)
);

CREATE TABLE payments (
    payment_id INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rental_id  INT NOT NULL REFERENCES rentals(rental_id) ON DELETE CASCADE,
    amount     NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    pay_method VARCHAR(20) NOT NULL CHECK (pay_method IN ('cash','card','transfer')),
    paid_at    TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE audit_log (
    log_id     INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    rental_id  INT,
    old_status VARCHAR(20) NOT NULL,
    new_status VARCHAR(20) NOT NULL,
    changed_at TIMESTAMP NOT NULL DEFAULT now()
);

-- ---------- 2. Триггерлер ----------
-- 2.1 Жалдау ашылғанда: көлік бос болуы тиіс, содан кейін мәртебесі 'rented' болады
CREATE OR REPLACE FUNCTION fn_rental_open() RETURNS trigger AS $$
BEGIN
    IF NEW.status = 'active' THEN
        IF (SELECT status FROM cars WHERE car_id = NEW.car_id) <> 'available' THEN
            RAISE EXCEPTION 'Көлік (id=%) қазір бос емес, жалдау ашу мүмкін емес', NEW.car_id;
        END IF;
        UPDATE cars SET status = 'rented' WHERE car_id = NEW.car_id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_rental_open BEFORE INSERT ON rentals
FOR EACH ROW EXECUTE FUNCTION fn_rental_open();

-- 2.2 Жалдау жабылғанда немесе бас тартылғанда көлік қайта 'available' болады
CREATE OR REPLACE FUNCTION fn_rental_close() RETURNS trigger AS $$
BEGIN
    IF OLD.status = 'active' AND NEW.status IN ('completed','cancelled') THEN
        UPDATE cars SET status = 'available' WHERE car_id = NEW.car_id;
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_rental_close AFTER UPDATE OF status ON rentals
FOR EACH ROW EXECUTE FUNCTION fn_rental_close();

-- 2.3 Мәртебе өзгерісін audit_log кестесіне жазу
CREATE OR REPLACE FUNCTION fn_rental_audit() RETURNS trigger AS $$
BEGIN
    IF OLD.status IS DISTINCT FROM NEW.status THEN
        INSERT INTO audit_log(rental_id, old_status, new_status)
        VALUES (NEW.rental_id, OLD.status, NEW.status);
    END IF;
    RETURN NEW;
END $$ LANGUAGE plpgsql;

CREATE TRIGGER trg_rental_audit AFTER UPDATE OF status ON rentals
FOR EACH ROW EXECUTE FUNCTION fn_rental_audit();

-- ---------- 3. Сақталатын процедуралар ----------
CREATE OR REPLACE PROCEDURE sp_create_rental(
    p_client INT, p_car INT, p_manager INT, p_start DATE, p_end DATE)
LANGUAGE plpgsql AS $$
DECLARE v_rate NUMERIC;
BEGIN
    SELECT cc.daily_rate INTO v_rate
    FROM cars c JOIN car_categories cc ON cc.category_id = c.category_id
    WHERE c.car_id = p_car;
    IF v_rate IS NULL THEN
        RAISE EXCEPTION 'Көлік табылмады: %', p_car;
    END IF;
    INSERT INTO rentals(client_id, car_id, manager_id, start_date, end_date,
                        daily_price, total_amount, status)
    VALUES (p_client, p_car, p_manager, p_start, p_end,
            v_rate, v_rate * (p_end - p_start + 1), 'active');
END $$;

CREATE OR REPLACE PROCEDURE sp_close_rental(p_rental INT)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE rentals SET status = 'completed' WHERE rental_id = p_rental AND status = 'active';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Белсенді жалдау табылмады: %', p_rental;
    END IF;
END $$;

-- ---------- 4. Тестілік деректер ----------
INSERT INTO car_categories(name, daily_rate, deposit_amount) VALUES
 ('Эконом', 15000, 50000), ('Комфорт', 22000, 80000), ('Бизнес', 38000, 150000);

INSERT INTO employees(full_name, role) VALUES
 ('Нұрлан Сәрсенов',  'manager'),
 ('Айгерім Қасымова', 'manager'),
 ('Ерболат Жақсыбаев','fleet_admin'),
 ('Дана Төлеубаева',  'accountant');

INSERT INTO clients(full_name, phone, driver_license, birth_date) VALUES
 ('Асел Нұрланқызы',    '+77011110001', 'KZ1000001', '1995-03-14'),
 ('Ержан Маратұлы',     '+77011110002', 'KZ1000002', '1990-07-21'),
 ('Динара Сағатқызы',   '+77011110003', 'KZ1000003', '1998-11-02'),
 ('Талғат Ермекұлы',    '+77011110004', 'KZ1000004', '1987-01-30'),
 ('Мөлдір Бақытқызы',   '+77011110005', 'KZ1000005', '2000-05-09'),
 ('Арман Қайратұлы',    '+77011110006', 'KZ1000006', '1993-09-17'),
 ('Гүлнар Төлегенқызы', '+77011110007', 'KZ1000007', '1985-12-25'),
 ('Бауыржан Омарұлы',   '+77011110008', 'KZ1000008', '1992-04-03'),
 ('Әлия Рахатқызы',     '+77011110009', 'KZ1000009', '1996-08-19'),
 ('Санжар Нұрсұлтанов', '+77011110010', 'KZ1000010', '1989-06-11'),
 ('Зарина Мұратқызы',   '+77011110011', 'KZ1000011', '1999-02-27'),
 ('Данияр Жұмабаев',    '+77011110012', 'KZ1000012', '1994-10-05');

INSERT INTO cars(category_id, brand, model, vin, plate_number, year, status) VALUES
 (1, 'Hyundai', 'Accent',  'KMHCT41AAEU000001', '123ABC01', 2022, 'available'),
 (1, 'Kia',     'Rio',     'KNADN41AAEU000002', '234BCD02', 2021, 'available'),
 (1, 'Lada',    'Vesta',   'XTAGFL110EU000003', '345CDE03', 2023, 'available'),
 (2, 'Toyota',  'Corolla', 'JTDBU4EE0EU000004', '456DEF04', 2022, 'available'),
 (2, 'Hyundai', 'Elantra', 'KMHD74LF0EU000005', '567EFG05', 2023, 'available'),
 (2, 'Kia',     'K5',      'KNAGT4L30EU000006', '678FGH06', 2023, 'available'),
 (2, 'Skoda',   'Octavia', 'TMBJG7NE0EU000007', '789GHI07', 2021, 'available'),
 (3, 'Toyota',  'Camry',   'JTNB11HK0EU000008', '890HIJ08', 2024, 'available'),
 (3, 'Kia',     'K8',      'KNALU4L30EU000009', '901IJK09', 2024, 'available'),
 (3, 'Mercedes','E-Class', 'WDDZF4JB0EU000010', '012JKL10', 2023, 'maintenance');

-- Аяқталған жалдаулар (триггер бос көлікті тексермейді, себебі мәртебесі active емес)
INSERT INTO rentals(client_id, car_id, manager_id, start_date, end_date, daily_price, total_amount, status)
SELECT 1 + (i % 12), 1 + (i % 9), 1 + (i % 2),
       DATE '2026-01-05' + (i * 13),
       DATE '2026-01-05' + (i * 13) + (i % 6 + 1),
       cc.daily_rate,
       cc.daily_rate * (i % 6 + 2),
       CASE WHEN i % 8 = 0 THEN 'cancelled' ELSE 'completed' END
FROM generate_series(0, 21) AS g(i)
JOIN cars c ON c.car_id = 1 + (i % 9)
JOIN car_categories cc ON cc.category_id = c.category_id;

-- Белсенді жалдаулар: көліктер триггер арқылы автоматты 'rented' болады
INSERT INTO rentals(client_id, car_id, manager_id, start_date, end_date, daily_price, total_amount, status) VALUES
 (2,  4, 1, DATE '2026-12-08', DATE '2026-12-14', 22000, 22000 * 7, 'active'),
 (5,  8, 2, DATE '2026-12-09', DATE '2026-12-12', 38000, 38000 * 4, 'active'),
 (9,  1, 1, DATE '2026-12-10', DATE '2026-12-16', 15000, 15000 * 7, 'active');

-- Төлемдер: аяқталған жалдауларға толық, белсенділерге бөлшектеп
INSERT INTO payments(rental_id, amount, pay_method, paid_at)
SELECT rental_id, total_amount,
       (ARRAY['card','cash','transfer'])[1 + (rental_id % 3)],
       start_date + TIME '10:30'
FROM rentals WHERE status = 'completed';

INSERT INTO payments(rental_id, amount, pay_method, paid_at)
SELECT rental_id, round(total_amount * 0.5, 2), 'card', start_date + TIME '12:00'
FROM rentals WHERE status = 'active';

-- Қарыз көрсету үшін: бас тартылған емес, ішінара ғана төленген бір аяқталған шарт
DELETE FROM payments WHERE payment_id = (SELECT min(payment_id) FROM payments p
                                         JOIN rentals r USING (rental_id) WHERE r.status='completed');

-- ---------- 5. Көріністер ----------
CREATE VIEW v_rental_summary AS
SELECT r.rental_id, c.full_name AS client, cr.brand || ' ' || cr.model AS car,
       cr.plate_number, r.start_date, r.end_date, r.total_amount,
       coalesce(sum(p.amount), 0) AS paid, r.status
FROM rentals r
JOIN clients c ON c.client_id = r.client_id
JOIN cars cr   ON cr.car_id = r.car_id
LEFT JOIN payments p ON p.rental_id = r.rental_id
GROUP BY r.rental_id, c.full_name, cr.brand, cr.model, cr.plate_number;

CREATE MATERIALIZED VIEW mv_monthly_rental_revenue AS
SELECT date_trunc('month', start_date)::date AS month,
       count(*) AS rentals_count, sum(total_amount) AS revenue
FROM rentals WHERE status <> 'cancelled'
GROUP BY 1 ORDER BY 1;

ANALYZE;
