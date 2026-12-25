-- Library Management System: tables, rules and reports.
-- Load this file once into an empty database.

SET NAMES utf8mb4;

-- ---------------------------------------------------------------- Tables

CREATE TABLE settings (
  id           TINYINT       PRIMARY KEY DEFAULT 1 CHECK (id = 1), -- only one row
  loan_days    INT           NOT NULL CHECK (loan_days > 0),
  max_loans    INT           NOT NULL CHECK (max_loans > 0),
  max_renewals INT           NOT NULL CHECK (max_renewals >= 0),
  fine_per_day DECIMAL(8, 2) NOT NULL CHECK (fine_per_day >= 0)
);

INSERT INTO settings (loan_days, max_loans, max_renewals, fine_per_day)
VALUES (14, 3, 1, 10.00);

CREATE TABLE books (
  id       INT AUTO_INCREMENT PRIMARY KEY,
  isbn     CHAR(13) UNIQUE CHECK (REGEXP_LIKE(isbn, '^[0-9]{13}$')), -- NULL for old books
  title    VARCHAR(200) NOT NULL CHECK (title <> ''),
  category VARCHAR(50)  NOT NULL CHECK (category <> ''),
  year     SMALLINT     NOT NULL,
  INDEX (title)
);

CREATE TABLE authors (
  id   INT AUTO_INCREMENT PRIMARY KEY,
  name VARCHAR(100) NOT NULL UNIQUE CHECK (name <> '')
);

-- A book can have several authors, and an author several books.
CREATE TABLE book_authors (
  book_id   INT NOT NULL,
  author_id INT NOT NULL,
  PRIMARY KEY (book_id, author_id),
  FOREIGN KEY (book_id) REFERENCES books (id),
  FOREIGN KEY (author_id) REFERENCES authors (id)
);

-- Each physical copy on the shelf has its own number.
CREATE TABLE copies (
  id        INT AUTO_INCREMENT PRIMARY KEY,
  book_id   INT     NOT NULL,
  withdrawn BOOLEAN NOT NULL DEFAULT FALSE, -- lost, damaged or removed
  FOREIGN KEY (book_id) REFERENCES books (id)
);

CREATE TABLE members (
  id        INT AUTO_INCREMENT PRIMARY KEY,
  name      VARCHAR(100) NOT NULL CHECK (name <> ''),
  email     VARCHAR(255) NOT NULL UNIQUE CHECK (email LIKE '_%@_%._%'),
  phone     VARCHAR(20)  NOT NULL,
  joined_on DATE         NOT NULL,
  active    BOOLEAN      NOT NULL DEFAULT TRUE
);

CREATE TABLE loans (
  id          INT AUTO_INCREMENT PRIMARY KEY,
  copy_id     INT  NOT NULL,
  member_id   INT  NOT NULL,
  borrowed_on DATE NOT NULL,
  due_on      DATE NOT NULL,
  returned_on DATE,
  renewals    INT  NOT NULL DEFAULT 0,
  -- Holds the copy number only while the book is out. Being UNIQUE, it makes
  -- it impossible to lend one copy to two people at once.
  open_copy_id INT AS (IF(returned_on IS NULL, copy_id, NULL)) STORED UNIQUE,
  CHECK (due_on >= borrowed_on),
  CHECK (returned_on >= borrowed_on),
  FOREIGN KEY (copy_id) REFERENCES copies (id),
  FOREIGN KEY (member_id) REFERENCES members (id)
);

CREATE TABLE fines (
  loan_id INT PRIMARY KEY,
  amount  DECIMAL(10, 2) NOT NULL CHECK (amount > 0),
  paid_on DATE,
  FOREIGN KEY (loan_id) REFERENCES loans (id)
);

-- ------------------------------------------------------------- Functions

DELIMITER $$

CREATE FUNCTION days_late(due DATE, on_day DATE) RETURNS INT
DETERMINISTIC NO SQL
RETURN GREATEST(DATEDIFF(on_day, due), 0)$$

-- The last digit of an ISBN-13 is worked out from the first twelve, so most
-- typing mistakes can be noticed.
CREATE FUNCTION is_valid_isbn(isbn VARCHAR(20)) RETURNS BOOLEAN
DETERMINISTIC NO SQL
BEGIN
  DECLARE i, total INT DEFAULT 0;
  IF NOT REGEXP_LIKE(isbn, '^[0-9]{13}$') THEN
    RETURN FALSE;
  END IF;
  WHILE i < 13 DO
    SET total = total + SUBSTRING(isbn, i + 1, 1) * IF(i % 2 = 0, 1, 3);
    SET i = i + 1;
  END WHILE;
  RETURN total % 10 = 0;
END$$

-- ------------------------------------------------------------ Procedures
-- Every change goes through one of these. Each one checks the rules and then
-- saves everything or nothing.

-- Stops the current procedure with a message for the librarian.
CREATE PROCEDURE refuse(IN reason VARCHAR(128))
SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = reason$$

-- Adds a book. Authors are a JSON list, such as '["First Author", "Second"]'.
CREATE PROCEDURE add_book(IN new_isbn VARCHAR(20), IN new_title VARCHAR(200),
                          IN new_authors JSON, IN new_category VARCHAR(50),
                          IN new_year SMALLINT, IN copy_count INT)
BEGIN
  DECLARE new_id INT;
  DECLARE clean_isbn VARCHAR(20) DEFAULT REPLACE(REPLACE(new_isbn, '-', ''), ' ', '');
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

  IF clean_isbn IS NOT NULL AND NOT is_valid_isbn(clean_isbn) THEN
    CALL refuse('This is not a valid ISBN-13. Use NULL if the book has none.');
  END IF;
  IF clean_isbn IS NOT NULL AND EXISTS (SELECT 1 FROM books WHERE isbn = clean_isbn) THEN
    CALL refuse('This book is already here. Use add_copies for more copies.');
  END IF;
  IF new_authors IS NULL OR JSON_TYPE(new_authors) <> 'ARRAY' OR JSON_LENGTH(new_authors) = 0 THEN
    CALL refuse('Give at least one author, like ["Author Name"].');
  END IF;

  START TRANSACTION;
  INSERT INTO books (isbn, title, category, year)
  VALUES (clean_isbn, TRIM(new_title), TRIM(new_category), new_year);
  SET new_id = LAST_INSERT_ID();

  -- Authors who are already known are used again.
  INSERT INTO authors (name)
  SELECT DISTINCT TRIM(a.name)
    FROM JSON_TABLE(new_authors, '$[*]' COLUMNS (name VARCHAR(100) PATH '$' ERROR ON ERROR)) AS a
      ON DUPLICATE KEY UPDATE id = authors.id;
  INSERT INTO book_authors (book_id, author_id)
  SELECT DISTINCT new_id, authors.id
    FROM JSON_TABLE(new_authors, '$[*]' COLUMNS (name VARCHAR(100) PATH '$' ERROR ON ERROR)) AS a
    JOIN authors ON authors.name = TRIM(a.name);

  CALL insert_copies(new_id, copy_count);
  COMMIT;
  SELECT new_id AS book, id AS new_copy FROM copies WHERE book_id = new_id;
END$$

-- Used by add_book and add_copies.
CREATE PROCEDURE insert_copies(IN the_book INT, IN copy_count INT)
BEGIN
  DECLARE i INT DEFAULT 0;
  IF copy_count IS NULL OR copy_count NOT BETWEEN 1 AND 100 THEN
    CALL refuse('The number of copies must be from 1 to 100.');
  END IF;
  WHILE i < copy_count DO
    INSERT INTO copies (book_id) VALUES (the_book);
    SET i = i + 1;
  END WHILE;
END$$

CREATE PROCEDURE add_copies(IN the_book INT, IN copy_count INT)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF NOT EXISTS (SELECT 1 FROM books WHERE id = the_book) THEN
    CALL refuse('There is no book with this number.');
  END IF;
  START TRANSACTION;
  CALL insert_copies(the_book, copy_count);
  COMMIT;
END$$

-- Takes a lost or damaged copy out of use. Its past loans are kept.
CREATE PROCEDURE withdraw_copy(IN the_copy INT)
BEGIN
  DECLARE found_copy INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  SELECT id INTO found_copy FROM copies WHERE id = the_copy FOR UPDATE;
  IF found_copy IS NULL THEN
    CALL refuse('There is no copy with this number.');
  END IF;
  IF EXISTS (SELECT 1 FROM loans WHERE open_copy_id = the_copy) THEN
    CALL refuse('This copy is on loan. Return it first.');
  END IF;
  UPDATE copies SET withdrawn = TRUE WHERE id = the_copy;
  COMMIT;
END$$

CREATE PROCEDURE add_member(IN new_name VARCHAR(100), IN new_email VARCHAR(255),
                            IN new_phone VARCHAR(20))
BEGIN
  IF EXISTS (SELECT 1 FROM members WHERE email = TRIM(new_email)) THEN
    CALL refuse('A member with this email already exists.');
  END IF;
  INSERT INTO members (name, email, phone, joined_on)
  VALUES (TRIM(new_name), TRIM(new_email), TRIM(new_phone), CURDATE());
  SELECT LAST_INSERT_ID() AS member;
END$$

-- Ends a membership. The member's history is kept.
CREATE PROCEDURE close_membership(IN the_member INT)
BEGIN
  DECLARE is_active BOOLEAN;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  SELECT active INTO is_active FROM members WHERE id = the_member FOR UPDATE;
  IF is_active IS NULL THEN
    CALL refuse('There is no member with this number.');
  END IF;
  IF EXISTS (SELECT 1 FROM loans WHERE member_id = the_member AND returned_on IS NULL) THEN
    CALL refuse('This member still has books on loan.');
  END IF;
  IF EXISTS (SELECT 1 FROM fines JOIN loans ON loans.id = fines.loan_id
              WHERE member_id = the_member AND paid_on IS NULL) THEN
    CALL refuse('This member still has a fine to pay.');
  END IF;
  UPDATE members SET active = FALSE WHERE id = the_member;
  COMMIT;
END$$

CREATE PROCEDURE borrow_copy(IN the_member INT, IN the_copy INT)
BEGIN
  DECLARE is_active, is_withdrawn BOOLEAN;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;

  START TRANSACTION;
  -- Lock the member and the copy before reading anything else. Two librarians
  -- lending at the same moment then have to take turns.
  SELECT active INTO is_active FROM members WHERE id = the_member FOR UPDATE;
  SELECT withdrawn INTO is_withdrawn FROM copies WHERE id = the_copy FOR UPDATE;

  IF is_active IS NULL THEN
    CALL refuse('There is no member with this number.');
  ELSEIF NOT is_active THEN
    CALL refuse('This membership is closed.');
  ELSEIF is_withdrawn IS NULL THEN
    CALL refuse('There is no copy with this number.');
  ELSEIF is_withdrawn THEN
    CALL refuse('This copy has been withdrawn.');
  ELSEIF EXISTS (SELECT 1 FROM loans WHERE open_copy_id = the_copy) THEN
    CALL refuse('This copy is already on loan.');
  ELSEIF EXISTS (SELECT 1 FROM fines JOIN loans ON loans.id = fines.loan_id
                  WHERE member_id = the_member AND paid_on IS NULL) THEN
    CALL refuse('This member has a fine to pay first.');
  ELSEIF EXISTS (SELECT 1 FROM loans WHERE member_id = the_member
                    AND returned_on IS NULL AND due_on < CURDATE()) THEN
    CALL refuse('This member has an overdue book to return first.');
  ELSEIF (SELECT COUNT(*) FROM loans WHERE member_id = the_member AND returned_on IS NULL)
         >= (SELECT max_loans FROM settings) THEN
    CALL refuse('This member already has the most books allowed.');
  END IF;

  INSERT INTO loans (copy_id, member_id, borrowed_on, due_on)
  SELECT the_copy, the_member, CURDATE(), CURDATE() + INTERVAL loan_days DAY FROM settings;
  COMMIT;
  SELECT id AS loan, due_on FROM loans WHERE open_copy_id = the_copy;
END$$

-- Finds and locks the open loan of a copy.
CREATE PROCEDURE lock_open_loan(IN the_copy INT, OUT the_loan INT)
BEGIN
  SELECT id INTO the_loan FROM loans WHERE open_copy_id = the_copy FOR UPDATE;
  IF the_loan IS NULL THEN
    CALL refuse('This copy is not on loan.');
  END IF;
END$$

-- Takes a book back, and adds a fine if it is late.
CREATE PROCEDURE return_copy(IN the_copy INT)
BEGIN
  DECLARE the_loan INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  CALL lock_open_loan(the_copy, the_loan);
  UPDATE loans SET returned_on = CURDATE() WHERE id = the_loan;
  INSERT INTO fines (loan_id, amount)
  SELECT loans.id, days_late(due_on, CURDATE()) * fine_per_day
    FROM loans CROSS JOIN settings
   WHERE loans.id = the_loan AND days_late(due_on, CURDATE()) * fine_per_day > 0;
  COMMIT;
  SELECT loans.id AS loan, days_late(due_on, returned_on) AS days_late,
         COALESCE(amount, 0) AS fine
    FROM loans LEFT JOIN fines ON fines.loan_id = loans.id
   WHERE loans.id = the_loan;
END$$

-- Gives the member a full loan period again, starting today.
CREATE PROCEDURE renew_copy(IN the_copy INT)
BEGIN
  DECLARE the_loan INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  CALL lock_open_loan(the_copy, the_loan);
  IF (SELECT due_on < CURDATE() FROM loans WHERE id = the_loan) THEN
    CALL refuse('This book is overdue, so it must be returned.');
  END IF;
  IF (SELECT renewals >= max_renewals FROM loans CROSS JOIN settings
       WHERE loans.id = the_loan) THEN
    CALL refuse('This loan can\'t be renewed again.');
  END IF;
  UPDATE loans CROSS JOIN settings
     SET due_on = CURDATE() + INTERVAL loan_days DAY, renewals = renewals + 1
   WHERE loans.id = the_loan;
  COMMIT;
  SELECT id AS loan, due_on FROM loans WHERE id = the_loan;
END$$

CREATE PROCEDURE pay_fine(IN the_loan INT)
BEGIN
  UPDATE fines SET paid_on = CURDATE() WHERE loan_id = the_loan AND paid_on IS NULL;
  IF ROW_COUNT() = 0 THEN
    CALL refuse('This loan has no fine to pay.');
  END IF;
END$$

-- Finds books by part of the title, author or category, or by exact ISBN.
CREATE PROCEDURE search_books(IN words VARCHAR(200))
SELECT * FROM book_list
 WHERE LOCATE(words, title) > 0 OR LOCATE(words, authors) > 0
    OR LOCATE(words, category) > 0 OR isbn = REPLACE(words, '-', '')
 ORDER BY title, book$$

DELIMITER ;

-- ----------------------------------------------------------------- Views

-- Every book with its authors and how many copies are on the shelf.
CREATE VIEW book_list AS
SELECT b.id AS book, b.title,
       (SELECT GROUP_CONCAT(a.name ORDER BY a.name SEPARATOR ', ')
          FROM book_authors ba JOIN authors a ON a.id = ba.author_id
         WHERE ba.book_id = b.id) AS authors,
       b.category, b.year, b.isbn,
       COUNT(c.id) AS copies,
       COUNT(c.id) - COUNT(l.id) AS on_shelf
  FROM books b
  LEFT JOIN copies c ON c.book_id = b.id AND NOT c.withdrawn
  LEFT JOIN loans l ON l.open_copy_id = c.id
 GROUP BY b.id;

-- Books that are out now, with the fine if they came back today.
CREATE VIEW current_loans AS
SELECT l.id AS loan, l.copy_id AS copy, b.title, m.name AS member, m.phone, l.due_on,
       days_late(l.due_on, CURDATE()) AS days_late,
       days_late(l.due_on, CURDATE()) * s.fine_per_day AS fine_so_far
  FROM loans l
  JOIN copies c ON c.id = l.copy_id
  JOIN books b ON b.id = c.book_id
  JOIN members m ON m.id = l.member_id
 CROSS JOIN settings s
 WHERE l.returned_on IS NULL;

CREATE VIEW overdue_loans AS
SELECT * FROM current_loans WHERE days_late > 0;

CREATE VIEW member_list AS
SELECT m.id AS member, m.name, m.email, m.phone, m.active,
       COUNT(l.id) AS total_loans,
       COUNT(IF(l.returned_on IS NULL, l.id, NULL)) AS books_out,
       COALESCE(SUM(IF(f.paid_on IS NULL, f.amount, 0)), 0) AS fines_to_pay
  FROM members m
  LEFT JOIN loans l ON l.member_id = m.id
  LEFT JOIN fines f ON f.loan_id = l.id
 GROUP BY m.id;

CREATE VIEW popular_books AS
SELECT RANK() OVER (ORDER BY COUNT(l.id) DESC) AS place, b.title, COUNT(l.id) AS times_borrowed
  FROM books b
  JOIN copies c ON c.book_id = b.id
  JOIN loans l ON l.copy_id = c.id
 GROUP BY b.id;
