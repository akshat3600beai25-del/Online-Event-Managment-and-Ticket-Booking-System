/*
DBMS PROJECT - ONLINE EVENT MANAGEMENT & TICKET BOOKING SYSTEM
SQL code extracted/organized from the uploaded 67-page project PDF.

IMPORTANT:
1. The PDF does not contain complete CREATE TABLE statements or sample-data scripts.
2. The PDF refers to a separate DBMS_Phase_4_MySQL_Programs.sql appendix file,
   but that separate file was not included in the uploaded PDF.
3. This file consolidates the MySQL code actually printed in Phase 4:
   2 cursor procedures, 2 stored procedures, 2 functions and 2 triggers,
   plus the execution/test statements printed in the report.
4. Create the Phase 3 tables first, then select your database below.
*/

-- Change this to the actual database name used in MySQL Workbench.
-- USE event_management;

DELIMITER $$

/* =========================================================
   1. CURSOR PROGRAM: EVENT TICKET SALES REPORT
   ========================================================= */

DROP PROCEDURE IF EXISTS sp_event_ticket_sales_cursor$$

CREATE PROCEDURE sp_event_ticket_sales_cursor()
BEGIN
    DECLARE v_done BOOLEAN DEFAULT FALSE;
    DECLARE v_event_id INT;
    DECLARE v_event_name VARCHAR(255);
    DECLARE v_capacity INT;
    DECLARE v_tickets_sold INT;

    DECLARE cur_events CURSOR FOR
        SELECT e.event_id,
               e.event_name,
               e.capacity,
               COUNT(t.ticket_id) AS tickets_sold
          FROM `EVENT` e
          LEFT JOIN `BOOKING` b
            ON b.event_id = e.event_id
           AND b.booking_status = 'Confirmed'
          LEFT JOIN `TICKET` t
            ON t.booking_id = b.booking_id
           AND t.ticket_status IN ('Active', 'Used')
         GROUP BY e.event_id, e.event_name, e.capacity
         ORDER BY e.event_id;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_event_ticket_sales;

    CREATE TEMPORARY TABLE tmp_event_ticket_sales (
        event_id INT,
        event_name VARCHAR(255),
        event_capacity INT,
        tickets_sold INT,
        remaining_capacity INT
    );

    OPEN cur_events;

    event_loop: LOOP
        FETCH cur_events
         INTO v_event_id, v_event_name, v_capacity, v_tickets_sold;

        IF v_done THEN
            LEAVE event_loop;
        END IF;

        INSERT INTO tmp_event_ticket_sales
        VALUES (
            v_event_id,
            v_event_name,
            v_capacity,
            v_tickets_sold,
            GREATEST(v_capacity - v_tickets_sold, 0)
        );
    END LOOP;

    CLOSE cur_events;

    SELECT *
      FROM tmp_event_ticket_sales
     ORDER BY event_id;
END$$


/* =========================================================
   2. CURSOR PROGRAM: AUTOMATIC COUPON EXPIRY PROCESSING
   ========================================================= */

DROP PROCEDURE IF EXISTS sp_expire_coupons_cursor$$

CREATE PROCEDURE sp_expire_coupons_cursor()
BEGIN
    DECLARE v_done BOOLEAN DEFAULT FALSE;
    DECLARE v_coupon_id INT;
    DECLARE v_coupon_code VARCHAR(100);
    DECLARE v_end_date DATE;
    DECLARE v_old_status VARCHAR(30);

    DECLARE cur_coupons CURSOR FOR
        SELECT coupon_id, coupon_code, end_date, status
          FROM `COUPON`
         WHERE status = 'Active'
         ORDER BY coupon_id;

    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_coupon_expiry_log;

    CREATE TEMPORARY TABLE tmp_coupon_expiry_log (
        coupon_id INT,
        coupon_code VARCHAR(100),
        previous_status VARCHAR(30),
        new_status VARCHAR(30),
        processed_at DATETIME
    );

    OPEN cur_coupons;

    coupon_loop: LOOP
        FETCH cur_coupons
         INTO v_coupon_id, v_coupon_code, v_end_date, v_old_status;

        IF v_done THEN
            LEAVE coupon_loop;
        END IF;

        IF v_end_date < CURDATE() THEN
            UPDATE `COUPON`
               SET status = 'Expired'
             WHERE coupon_id = v_coupon_id;

            INSERT INTO tmp_coupon_expiry_log
            VALUES (
                v_coupon_id,
                v_coupon_code,
                v_old_status,
                'Expired',
                NOW()
            );
        END IF;
    END LOOP;

    CLOSE cur_coupons;

    SELECT *
      FROM tmp_coupon_expiry_log
     ORDER BY coupon_id;
END$$


/* =========================================================
   3. STORED PROCEDURE: CONFIRM BOOKING
   ========================================================= */

DROP PROCEDURE IF EXISTS sp_confirm_booking$$

CREATE PROCEDURE sp_confirm_booking(IN p_booking_id INT)
BEGIN
    DECLARE v_booking_count INT DEFAULT 0;
    DECLARE v_ticket_count INT DEFAULT 0;
    DECLARE v_successful_payment_count INT DEFAULT 0;
    DECLARE v_payment_amount DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_expected_amount DECIMAL(10,2) DEFAULT 0.00;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    SELECT COUNT(*)
      INTO v_booking_count
      FROM `BOOKING`
     WHERE booking_id = p_booking_id
     FOR UPDATE;

    IF v_booking_count = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Booking does not exist.';
    END IF;

    SELECT COUNT(*)
      INTO v_ticket_count
      FROM `TICKET`
     WHERE booking_id = p_booking_id;

    IF v_ticket_count = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Booking cannot be confirmed without a ticket.';
    END IF;

    SELECT COUNT(*), COALESCE(MAX(amount), 0.00)
      INTO v_successful_payment_count, v_payment_amount
      FROM `PAYMENT`
     WHERE booking_id = p_booking_id
       AND payment_status = 'Successful';

    IF v_successful_payment_count = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'A successful payment is required.';
    END IF;

    SET v_expected_amount = fn_booking_payable_amount(p_booking_id);

    IF v_expected_amount IS NULL OR v_payment_amount <> v_expected_amount THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Payment amount does not match booking payable amount.';
    END IF;

    UPDATE `BOOKING`
       SET booking_status = 'Confirmed',
           payment_status = 'Successful'
     WHERE booking_id = p_booking_id;

    COMMIT;

    SELECT 'Booking confirmed successfully.' AS result_message,
           p_booking_id AS booking_id;
END$$


/* =========================================================
   4. STORED PROCEDURE: CANCEL BOOKING
   ========================================================= */

DROP PROCEDURE IF EXISTS sp_cancel_booking$$

CREATE PROCEDURE sp_cancel_booking(IN p_booking_id INT)
BEGIN
    DECLARE v_booking_count INT DEFAULT 0;
    DECLARE v_current_status VARCHAR(30);

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    SELECT COUNT(*)
      INTO v_booking_count
      FROM `BOOKING`
     WHERE booking_id = p_booking_id;

    IF v_booking_count = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Booking does not exist.';
    END IF;

    SELECT booking_status
      INTO v_current_status
      FROM `BOOKING`
     WHERE booking_id = p_booking_id
     FOR UPDATE;

    IF v_current_status NOT IN ('Pending', 'Confirmed') THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Only Pending or Confirmed bookings can be cancelled.';
    END IF;

    UPDATE `TICKET`
       SET ticket_status = 'Cancelled'
     WHERE booking_id = p_booking_id
       AND ticket_status = 'Active';

    UPDATE `BOOKING`
       SET booking_status = 'Cancelled'
     WHERE booking_id = p_booking_id;

    COMMIT;

    SELECT 'Booking and active tickets cancelled.' AS result_message,
           p_booking_id AS booking_id;
END$$


/* =========================================================
   5. FUNCTION: CALCULATE BOOKING PAYABLE AMOUNT
   ========================================================= */

DROP FUNCTION IF EXISTS fn_booking_payable_amount$$

CREATE FUNCTION fn_booking_payable_amount(p_booking_id INT)
RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
    DECLARE v_ticket_total DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_discount DECIMAL(10,2) DEFAULT 0.00;

    DECLARE EXIT HANDLER FOR NOT FOUND
        RETURN NULL;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
        RETURN NULL;

    SELECT COALESCE(SUM(tt.price), 0.00)
      INTO v_ticket_total
      FROM `TICKET` t
      JOIN `TICKET_TYPE` tt
        ON tt.ticket_type_id = t.ticket_type_id
     WHERE t.booking_id = p_booking_id;

    SELECT COALESCE(discount_amount, 0.00)
      INTO v_discount
      FROM `BOOKING`
     WHERE booking_id = p_booking_id;

    RETURN GREATEST(v_ticket_total - v_discount, 0.00);
END$$


/* =========================================================
   6. FUNCTION: CALCULATE EVENT AVAILABLE CAPACITY
   ========================================================= */

DROP FUNCTION IF EXISTS fn_event_available_capacity$$

CREATE FUNCTION fn_event_available_capacity(p_event_id INT)
RETURNS INT
READS SQL DATA
BEGIN
    DECLARE v_remaining INT DEFAULT NULL;

    DECLARE EXIT HANDLER FOR NOT FOUND
        RETURN NULL;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
        RETURN NULL;

    SELECT e.capacity - COUNT(t.ticket_id)
      INTO v_remaining
      FROM `EVENT` e
      LEFT JOIN `BOOKING` b
        ON b.event_id = e.event_id
       AND b.booking_status = 'Confirmed'
      LEFT JOIN `TICKET` t
        ON t.booking_id = b.booking_id
       AND t.ticket_status IN ('Active', 'Used')
     WHERE e.event_id = p_event_id
     GROUP BY e.capacity;

    RETURN v_remaining;
END$$


/* =========================================================
   7. TRIGGER: VALIDATE REVIEW BEFORE INSERT
   ========================================================= */

DROP TRIGGER IF EXISTS trg_review_before_insert$$

CREATE TRIGGER trg_review_before_insert
BEFORE INSERT ON `REVIEW`
FOR EACH ROW
BEGIN
    DECLARE v_event_date DATE;
    DECLARE v_attended_count INT DEFAULT 0;

    IF NEW.rating < 1 OR NEW.rating > 5 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Review rating must be between 1 and 5.';
    END IF;

    SELECT event_date
      INTO v_event_date
      FROM `EVENT`
     WHERE event_id = NEW.event_id;

    IF v_event_date >= CURDATE() THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'A review can be submitted only after the event date.';
    END IF;

    SELECT COUNT(*)
      INTO v_attended_count
      FROM `BOOKING` b
      JOIN `TICKET` t
        ON t.booking_id = b.booking_id
     WHERE b.user_id = NEW.user_id
       AND b.event_id = NEW.event_id
       AND t.ticket_status = 'Used';

    IF v_attended_count = 0 THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'Only a customer with a Used ticket can review this event.';
    END IF;
END$$


/* =========================================================
   8. TRIGGER: VALIDATE TICKET STATUS BEFORE UPDATE
   ========================================================= */

DROP TRIGGER IF EXISTS trg_ticket_before_update$$

CREATE TRIGGER trg_ticket_before_update
BEFORE UPDATE ON `TICKET`
FOR EACH ROW
BEGIN
    IF NEW.ticket_status = 'Used' THEN
        IF OLD.ticket_status IN ('Cancelled', 'Refunded') THEN
            SIGNAL SQLSTATE '45000'
                SET MESSAGE_TEXT = 'Cancelled or refunded tickets cannot be checked in.';
        END IF;

        IF NEW.check_in_time IS NULL THEN
            SET NEW.check_in_time = NOW();
        END IF;
    END IF;

    IF NEW.ticket_status IN ('Cancelled', 'Refunded')
       AND NEW.check_in_time IS NOT NULL THEN
        SIGNAL SQLSTATE '45000'
            SET MESSAGE_TEXT = 'A checked-in ticket cannot be cancelled or refunded.';
    END IF;
END$$

DELIMITER ;


/* =========================================================
   9. EXECUTION / TEST QUERIES FROM THE PROJECT REPORT
   Run these individually after creating the programs.
   Replace sample IDs with valid IDs from your own tables.
   ========================================================= */

-- Cursor 1: Event ticket sales report
CALL sp_event_ticket_sales_cursor();

-- Cursor 2: Expire coupons
CALL sp_expire_coupons_cursor();

-- Stored procedure 1: Confirm booking
CALL sp_confirm_booking(1);

-- Stored procedure 2: Cancel booking
CALL sp_cancel_booking(2);

-- Function 1: Booking payable amount
SELECT fn_booking_payable_amount(1) AS payable_amount;

-- Function 2: Event remaining capacity
SELECT fn_event_available_capacity(1) AS remaining_capacity;

-- Trigger 1: Example review insertion.
-- Use an event that has already taken place and a user with a Used ticket.
-- Replace these sample IDs with valid records.
-- INSERT INTO `REVIEW`
--     (review_id, user_id, event_id, rating, comment, review_date)
-- VALUES
--     (9001, 1, 1, 5, 'Great event!', CURDATE());

-- Trigger 2: Example ticket check-in.
-- Use a valid Active ticket.
-- UPDATE `TICKET`
--    SET ticket_status = 'Used'
--  WHERE ticket_id = 1;


/* =========================================================
   10. OPTIONAL INSPECTION QUERIES
   These are useful for checking your existing project data.
   ========================================================= */

-- Show all tables in the selected database
SHOW TABLES;

-- View all users
-- SELECT * FROM `USER`;

-- View all venues
-- SELECT * FROM `VENUE`;

-- View all events
-- SELECT * FROM `EVENT`;

-- View all ticket types
-- SELECT * FROM `TICKET_TYPE`;

-- View all bookings
-- SELECT * FROM `BOOKING`;

-- View all tickets
-- SELECT * FROM `TICKET`;

-- View all payments
-- SELECT * FROM `PAYMENT`;

-- View all reviews
-- SELECT * FROM `REVIEW`;

-- View all coupons
-- SELECT * FROM `COUPON`;

-- View all coupon applications
-- SELECT * FROM `COUPON_APPLICATION`;
