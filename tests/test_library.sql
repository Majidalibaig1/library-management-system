-- Tests for library.sql. Run them in a new database whose name ends in _test.
-- The first failure stops the run with an error.

SET NAMES utf8mb4;

DELIMITER $$

CREATE PROCEDURE check_database()
IF DATABASE() NOT LIKE '%\_test' OR EXISTS (SELECT 1 FROM members) OR EXISTS (SELECT 1 FROM books) THEN
  CALL refuse('Run the tests in an empty database whose name ends in _test.');
END IF$$

CREATE PROCEDURE expect(IN test VARCHAR(200), IN actual TEXT, IN expected TEXT)
BEGIN
  DECLARE problem VARCHAR(128) DEFAULT LEFT(CONCAT('FAILED ', test, ': got ',
    COALESCE(actual, 'NULL'), ', expected ', COALESCE(expected, 'NULL')), 128);
  IF NOT actual <=> expected THEN
    CALL refuse(problem);
  END IF;
  SELECT CONCAT('ok - ', test) AS result;
END$$

-- Runs a statement that must be refused with a message containing some words.
CREATE PROCEDURE expect_refusal(IN statement_text TEXT, IN words VARCHAR(100))
BEGIN
  DECLARE message TEXT DEFAULT 'no error';
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 message = MESSAGE_TEXT;
    SET @statement_text = statement_text;
    PREPARE s FROM @statement_text;
    EXECUTE s;
  END;
  CALL expect(CONCAT('refused: ', statement_text), IF(LOCATE(words, message), words, message), words);
END$$

DELIMITER ;

CALL check_database();

-- The tests choose the date themselves, so they give the same result every day.
SET TIMESTAMP = UNIX_TIMESTAMP('2026-03-01 10:00:00');

-- Books and copies: 1-2 Clean Code, 3 Design Patterns, 4-6 Animal Farm
CALL add_book('978-0-13-235088-4', ' Clean Code ', '["Robert C. Martin"]', 'Computing', 2008, 2);
CALL add_book('9780201633610', 'Design Patterns', '["Erich Gamma", "Richard Helm"]', 'Computing', 1994, 1);
CALL add_book(NULL, 'Animal Farm', '["George Orwell"]', 'Fiction', 1945, 3);
CALL expect('a book has all its authors',
  (SELECT authors FROM book_list WHERE book = 2), 'Erich Gamma, Richard Helm');
CALL expect('spaces and hyphens are removed',
  (SELECT CONCAT(title, '/', isbn) FROM book_list WHERE book = 1), 'Clean Code/9780132350884');
CALL add_book(NULL, 'Essays', '["George Orwell", "George Orwell"]', 'Essays', 1950, 1);
CALL expect('a known author is used again', (SELECT COUNT(*) FROM authors), 4);

CALL expect_refusal('CALL add_book("9780132350885", "X", \'["A"]\', "C", 2000, 1)', 'not a valid ISBN');
CALL expect_refusal('CALL add_book("978013235088X", "X", \'["A"]\', "C", 2000, 1)', 'not a valid ISBN');
CALL expect_refusal('CALL add_book("9780132350884", "X", \'["A"]\', "C", 2000, 1)', 'already here');
CALL expect_refusal('CALL add_book(NULL, "X", \'[]\', "C", 2000, 1)', 'at least one author');
CALL expect_refusal('CALL add_book(NULL, "X", \'["New Author"]\', "C", 2000, 0)', 'number of copies');
CALL expect_refusal('CALL add_book(NULL, " ", \'["New Author"]\', "C", 2000, 1)', 'violated');
CALL expect('a refused book leaves nothing behind',
  (SELECT CONCAT((SELECT COUNT(*) FROM books), '/', (SELECT COUNT(*) FROM authors))), '4/4');
CALL add_copies(4, 2);
CALL expect('copies can be added', (SELECT copies FROM book_list WHERE book = 4), 3);
CALL expect_refusal('CALL add_copies(99, 1)', 'no book');

-- Members
CALL add_member('Ayesha Khan', 'ayesha@example.com', '0300 5550121');
CALL add_member('Bilal Ahmed', 'bilal@example.com', '0321 5550142');
CALL expect_refusal('CALL add_member("Other", "AYESHA@example.com", "1")', 'already exists');
CALL expect_refusal('CALL add_member("Other", "not an email", "1")', 'violated');

-- Borrowing
CALL borrow_copy(1, 1);
CALL expect('a loan lasts 14 days', (SELECT due_on FROM current_loans WHERE copy = 1), '2026-03-15');
CALL expect('a borrowed copy leaves the shelf', (SELECT on_shelf FROM book_list WHERE book = 1), 1);
CALL expect_refusal('CALL borrow_copy(2, 1)', 'already on loan');
CALL expect_refusal('CALL borrow_copy(99, 2)', 'no member');
CALL expect_refusal('CALL borrow_copy(2, 99)', 'no copy');
CALL expect_refusal('INSERT INTO loans (copy_id, member_id, borrowed_on, due_on) VALUES (1, 2, "2026-03-01", "2026-03-15")',
  'Duplicate entry');
CALL borrow_copy(1, 3);
CALL borrow_copy(1, 4);
CALL expect_refusal('CALL borrow_copy(1, 5)', 'most books allowed');

-- Renewing
SET TIMESTAMP = UNIX_TIMESTAMP('2026-03-10 10:00:00');
CALL renew_copy(1);
CALL expect('renewing starts a new period today',
  (SELECT due_on FROM current_loans WHERE copy = 1), '2026-03-24');
CALL expect_refusal('CALL renew_copy(1)', 'renewed again');
CALL expect_refusal('CALL renew_copy(2)', 'not on loan');

-- Returning on the last day costs nothing
SET TIMESTAMP = UNIX_TIMESTAMP('2026-03-15 23:00:00');
CALL return_copy(3);
CALL expect('no fine on the due date', (SELECT COUNT(*) FROM fines), 0);
CALL expect_refusal('CALL return_copy(3)', 'not on loan');

-- Returning late
SET TIMESTAMP = UNIX_TIMESTAMP('2026-03-18 00:30:00');
CALL expect('only late books are overdue',
  (SELECT GROUP_CONCAT(CONCAT_WS(':', copy, days_late, fine_so_far)) FROM overdue_loans), '4:3:30.00');
CALL expect_refusal('CALL renew_copy(4)', 'overdue');
CALL expect_refusal('CALL borrow_copy(1, 5)', 'overdue book');
CALL return_copy(4);
CALL expect('three days late costs 30', (SELECT amount FROM fines), '30.00');
CALL expect_refusal('CALL borrow_copy(1, 5)', 'fine to pay');
CALL return_copy(1);
CALL expect_refusal('CALL close_membership(1)', 'fine to pay');
CALL expect('the member list shows the fine',
  (SELECT CONCAT(total_loans, '/', books_out, '/', fines_to_pay) FROM member_list WHERE member = 1),
  '3/0/30.00');
CALL pay_fine((SELECT loan_id FROM fines));
CALL expect_refusal('CALL pay_fine(3)', 'no fine');
CALL borrow_copy(1, 1);
CALL expect('a returned copy can be lent again', (SELECT COUNT(*) FROM loans WHERE copy_id = 1), 2);
CALL expect('popular books are ranked',
  (SELECT GROUP_CONCAT(place, ' ', title ORDER BY place, title SEPARATOR ', ') FROM popular_books),
  '1 Clean Code, 2 Animal Farm, 2 Design Patterns');

-- Withdrawing copies and closing memberships
CALL expect_refusal('CALL withdraw_copy(1)', 'on loan');
CALL withdraw_copy(2);
CALL expect_refusal('CALL borrow_copy(2, 2)', 'withdrawn');
CALL expect('withdrawn copies are not counted', (SELECT copies FROM book_list WHERE book = 1), 1);
CALL expect_refusal('CALL close_membership(1)', 'books on loan');
CALL close_membership(2);
CALL expect_refusal('CALL borrow_copy(2, 5)', 'membership is closed');

SELECT 'All tests passed' AS result;
