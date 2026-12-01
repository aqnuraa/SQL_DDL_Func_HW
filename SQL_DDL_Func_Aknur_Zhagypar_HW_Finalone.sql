-- TASK 1: Dynamic quarterly sales revenue by category

CREATE OR REPLACE VIEW public.sales_revenue_by_category_qtr AS
SELECT
    c.name AS category,
    SUM(p.amount) AS total_sales_revenue
FROM public.payment AS p
JOIN public.rental AS r
    ON r.rental_id = p.rental_id
JOIN public.inventory AS i
    ON i.inventory_id = r.inventory_id
JOIN public.film_category AS fc
    ON fc.film_id = i.film_id
JOIN public.category AS c
    ON c.category_id = fc.category_id
WHERE p.payment_date >= DATE_TRUNC('quarter', CURRENT_DATE)
  AND p.payment_date < DATE_TRUNC('quarter', CURRENT_DATE) + INTERVAL '3 months'
GROUP BY c.category_id, c.name
HAVING SUM(p.amount) > 0;

COMMENT ON VIEW public.sales_revenue_by_category_qtr IS
'Total payment revenue by film category for the current calendar quarter.';

-- Verification with the historical payment data in the DVD Rental database.
-- This uses the earliest quarter available in the data because the current
-- calendar quarter may not contain any payments in this sample database.
WITH selected_quarter AS (
    SELECT DATE_TRUNC('quarter', MIN(payment_date)) AS quarter_start
    FROM public.payment
),
historical_revenue AS (
    SELECT
        c.name AS category,
        SUM(p.amount) AS total_sales_revenue
    FROM selected_quarter AS q
    JOIN public.payment AS p
      ON p.payment_date >= q.quarter_start
     AND p.payment_date < q.quarter_start + INTERVAL '3 months'
    JOIN public.rental AS r ON r.rental_id = p.rental_id
    JOIN public.inventory AS i ON i.inventory_id = r.inventory_id
    JOIN public.film_category AS fc ON fc.film_id = i.film_id
    JOIN public.category AS c ON c.category_id = fc.category_id
    GROUP BY c.category_id, c.name
    HAVING SUM(p.amount) > 0
)
SELECT *
FROM historical_revenue
ORDER BY total_sales_revenue DESC;

-- Performance:
-- The payment_date condition limits the payment rows to one quarter.
-- An index on payment(payment_date) can help when the payment table is large.
-- The joins use primary-key/foreign-key columns; EXPLAIN (ANALYZE, BUFFERS)
-- can be used by an administrator to inspect the actual execution plan.


-- TASK 2: Sales revenue by category for the quarter containing a selected date

DROP FUNCTION IF EXISTS public.get_sales_revenue_by_category_qtr(TEXT);

CREATE OR REPLACE FUNCTION public.get_sales_revenue_by_category_qtr(
    p_date DATE DEFAULT CURRENT_DATE
)
RETURNS TABLE (
    category VARCHAR(25),
    total_sales_revenue NUMERIC
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_quarter_start DATE;
    v_quarter_end DATE;
BEGIN
    IF p_date IS NULL THEN
        RAISE EXCEPTION 'The date parameter cannot be NULL';
    END IF;

    v_quarter_start := DATE_TRUNC('quarter', p_date)::DATE;
    v_quarter_end := (v_quarter_start + INTERVAL '3 months')::DATE;

    RETURN QUERY
    SELECT
        c.name::VARCHAR(25),
        SUM(p.amount)::NUMERIC
    FROM public.payment AS p
    JOIN public.rental AS r ON r.rental_id = p.rental_id
    JOIN public.inventory AS i ON i.inventory_id = r.inventory_id
    JOIN public.film_category AS fc ON fc.film_id = i.film_id
    JOIN public.category AS c ON c.category_id = fc.category_id
    WHERE p.payment_date >= v_quarter_start
      AND p.payment_date < v_quarter_end
    GROUP BY c.category_id, c.name
    HAVING SUM(p.amount) > 0
    ORDER BY SUM(p.amount) DESC;

    IF NOT FOUND THEN
        RAISE NOTICE 'No sales were found for the quarter containing %', p_date;
    END IF;
END;
$$;

-- Example calls (commented out so the script can be rerun without test output):
-- SELECT * FROM public.get_sales_revenue_by_category_qtr(DATE '2017-02-15');
-- SELECT * FROM public.get_sales_revenue_by_category_qtr();
-- SELECT * FROM public.get_sales_revenue_by_category_qtr(NULL);
-- An invalid date literal, for example DATE '2017-15-40', is rejected by
-- PostgreSQL before the function is called.


-- TASK 3: Most popular film by country

CREATE OR REPLACE FUNCTION public.most_popular_films_by_countries(
    p_countries TEXT[]
)
RETURNS TABLE (
    country TEXT,
    film TEXT,
    rating TEXT,
    language TEXT,
    length INTEGER,
    release_year INTEGER
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_country TEXT;
BEGIN
    IF p_countries IS NULL OR cardinality(p_countries) = 0 THEN
        RAISE EXCEPTION 'Country array cannot be empty';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM unnest(p_countries) AS x(country_name)
        WHERE country_name IS NULL OR btrim(country_name) = ''
    ) THEN
        RAISE EXCEPTION 'Country names cannot be NULL or empty';
    END IF;

    FOR v_country IN
        SELECT DISTINCT btrim(x.country_name)
        FROM unnest(p_countries) AS x(country_name)
    LOOP
        IF NOT EXISTS (
            SELECT 1
            FROM public.country AS co
            WHERE LOWER(co.country) = LOWER(v_country)
        ) THEN
            RAISE NOTICE 'Country "%" was not found in the database', v_country;
        END IF;
    END LOOP;

    RETURN QUERY
    WITH input_countries AS (
        SELECT DISTINCT btrim(x.country_name) AS country_name
        FROM unnest(p_countries) AS x(country_name)
    ),
    rental_counts AS (
        SELECT
            co.country_id,
            f.film_id,
            COUNT(*) AS rental_count
        FROM public.country AS co
        JOIN public.city AS ci ON ci.country_id = co.country_id
        JOIN public.address AS a ON a.city_id = ci.city_id
        JOIN public.customer AS cu ON cu.address_id = a.address_id
        JOIN public.rental AS r ON r.customer_id = cu.customer_id
        JOIN public.inventory AS i ON i.inventory_id = r.inventory_id
        JOIN public.film AS f ON f.film_id = i.film_id
        GROUP BY co.country_id, f.film_id
    ),
    ranked_films AS (
        SELECT
            rc.country_id,
            f.title,
            f.rating::TEXT AS film_rating,
            l.name AS film_language,
            f.length AS film_length,
            f.release_year AS film_year,
            ROW_NUMBER() OVER (
                PARTITION BY rc.country_id
                ORDER BY rc.rental_count DESC, f.title, f.film_id
            ) AS rn
        FROM rental_counts AS rc
        JOIN public.film AS f ON f.film_id = rc.film_id
        JOIN public.language AS l ON l.language_id = f.language_id
    )
    SELECT
        ic.country_name::TEXT,
        rf.title::TEXT,
        rf.film_rating,
        rf.film_language::TEXT,
        rf.film_length::INTEGER,
        rf.film_year::INTEGER
    FROM input_countries AS ic
    LEFT JOIN public.country AS co
      ON LOWER(co.country) = LOWER(ic.country_name)
    LEFT JOIN ranked_films AS rf
      ON rf.country_id = co.country_id
     AND rf.rn = 1
    ORDER BY ic.country_name;
END;
$$;

-- Example call:
-- SELECT * FROM public.most_popular_films_by_countries(
--     ARRAY['Afghanistan', 'Brazil', 'United States', 'Nonexistent Country']::TEXT[]
-- );


-- TASK 4: Find available films by partial title.
-- One result is returned per film. The latest rental is selected across
-- every inventory copy belonging to that film.

CREATE OR REPLACE FUNCTION public.films_in_stock_by_title(
    p_title TEXT
)
RETURNS TABLE (
    row_num BIGINT,
    film_title TEXT,
    language TEXT,
    customer_name TEXT,
    rental_date TIMESTAMP
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF p_title IS NULL OR btrim(p_title) = '' THEN
        RAISE EXCEPTION 'Film title pattern cannot be empty';
    END IF;

    RETURN QUERY
    WITH film_latest_rental AS (
        SELECT
            f.film_id,
            f.title,
            l.name AS language_name,
            latest_rental.customer_id,
            latest_rental.rental_date,
            latest_rental.return_date
        FROM public.film AS f
        JOIN public.language AS l
          ON l.language_id = f.language_id
        LEFT JOIN LATERAL (
            SELECT
                r.customer_id,
                r.rental_date,
                r.return_date
            FROM public.inventory AS i
            JOIN public.rental AS r
              ON r.inventory_id = i.inventory_id
            WHERE i.film_id = f.film_id
            ORDER BY r.rental_date DESC, r.rental_id DESC
            LIMIT 1
        ) AS latest_rental ON TRUE
        WHERE f.title ILIKE p_title
    ),
    available_films AS (
        SELECT
            flr.film_id,
            flr.title,
            flr.language_name,
            (cu.first_name || ' ' || cu.last_name)::TEXT AS last_customer,
            flr.rental_date
        FROM film_latest_rental AS flr
        LEFT JOIN public.customer AS cu
          ON cu.customer_id = flr.customer_id
        WHERE flr.rental_date IS NULL
           OR flr.return_date IS NOT NULL
    )
    SELECT
        (
            SELECT COUNT(*)::BIGINT
            FROM available_films AS earlier
            WHERE (earlier.title, earlier.film_id) <= (af.title, af.film_id)
        ) AS row_num,
        af.title::TEXT,
        af.language_name::TEXT,
        af.last_customer::TEXT,
        af.rental_date::TIMESTAMP
    FROM available_films AS af
    ORDER BY af.title, af.film_id;

    IF NOT FOUND THEN
        RAISE NOTICE 'No available films were found for title pattern "%"', p_title;
    END IF;
END;
$$;

-- Example calls:
-- SELECT * FROM public.films_in_stock_by_title('%love%');
-- SELECT * FROM public.films_in_stock_by_title('%xyznonexistentfilm%');


-- TASK 5: Add a new movie

-- Insert the optional Klingon language only if it is not already present.
INSERT INTO public.language (name)
SELECT 'Klingon'
WHERE NOT EXISTS (
    SELECT 1
    FROM public.language
    WHERE LOWER(BTRIM(name)) = 'klingon'
);

CREATE OR REPLACE FUNCTION public.new_movie(
    p_title TEXT,
    p_release_year INTEGER DEFAULT NULL,
    p_language TEXT DEFAULT 'Klingon'
)
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_film_id INTEGER;
    v_language_id INTEGER;
    v_year INTEGER;
    v_title TEXT;
BEGIN
    v_title := BTRIM(p_title);

    IF v_title IS NULL OR v_title = '' THEN
        RAISE EXCEPTION 'Movie title cannot be empty';
    END IF;

    v_year := COALESCE(p_release_year, EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER);

    -- Serialize calls for the same normalized title.
    PERFORM pg_advisory_xact_lock(
        hashtext('public.new_movie'),
        hashtext(LOWER(v_title))
    );

    IF EXISTS (
        SELECT 1
        FROM public.film AS f
        WHERE LOWER(BTRIM(f.title)) = LOWER(v_title)
    ) THEN
        RAISE NOTICE 'Movie "%" already exists; no row was inserted', v_title;
        RETURN NULL;
    END IF;

    SELECT l.language_id
    INTO v_language_id
    FROM public.language AS l
    WHERE LOWER(BTRIM(l.name)) = LOWER(BTRIM(p_language))
    ORDER BY l.language_id
    LIMIT 1;

    IF v_language_id IS NULL THEN
        RAISE EXCEPTION 'Language "%" does not exist', p_language;
    END IF;

    INSERT INTO public.film (
        title,
        release_year,
        language_id,
        rental_duration,
        rental_rate,
        replacement_cost
    )
    VALUES (
        v_title,
        v_year,
        v_language_id,
        3,
        4.99,
        19.99
    )
    RETURNING film_id INTO v_film_id;

    RETURN v_film_id;
END;
$$;

-- Test calls are intentionally commented out so rerunning this file
-- does not add test movies or produce duplicate test data.
-- SELECT public.new_movie('MY TEST MOVIE 2026', 2026, 'English');
-- SELECT public.new_movie('MY TEST MOVIE 2026', 2026, 'English');
-- SELECT public.new_movie('ANOTHER TEST MOVIE 2026', 2026, 'NonexistentLanguage');

-- Insertion failure and transaction behaviour:
-- PostgreSQL treats an INSERT statement atomically. If a constraint,
-- trigger, or other error makes the INSERT fail, the row is not partially
-- stored. In an explicit transaction, the transaction enters an aborted
-- state and must be rolled back (or the error handled with a savepoint).
-- A sequence value may still be consumed even when the INSERT fails.
