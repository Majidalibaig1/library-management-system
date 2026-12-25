-- Optional example data. The members are made up. Load it into a new library,
-- because the loans below expect the copies to be numbered from 1.

SET NAMES utf8mb4;

CALL add_book('978-0-13-235088-4', 'Clean Code', '["Robert C. Martin"]', 'Computing', 2008, 2);
CALL add_book('978-0-201-63361-0', 'Design Patterns',
  '["Erich Gamma", "Richard Helm", "Ralph Johnson", "John Vlissides"]', 'Computing', 1994, 1);
CALL add_book('978-0-201-61622-4', 'The Pragmatic Programmer',
  '["Andrew Hunt", "David Thomas"]', 'Computing', 1999, 1);
CALL add_book('978-0-262-03384-8', 'Introduction to Algorithms',
  '["Thomas H. Cormen", "Charles E. Leiserson", "Ronald L. Rivest", "Clifford Stein"]',
  'Computing', 2009, 2);
CALL add_book('978-0-452-28423-4', 'Nineteen Eighty-Four', '["George Orwell"]', 'Fiction', 1949, 2);
CALL add_book(NULL, 'Animal Farm', '["George Orwell"]', 'Fiction', 1945, 1);
CALL add_book(NULL, 'Aag Ka Darya', '["Qurratulain Hyder"]', 'Fiction', 1959, 1);

CALL add_member('Ayesha Khan', 'ayesha@example.com', '0300 5550121');
CALL add_member('Bilal Ahmed', 'bilal@example.com', '0321 5550142');
CALL add_member('Fatima Noor', 'fatima@example.com', '0333 5550187');
CALL add_member('Hassan Raza', 'hassan@example.com', '0345 5550110');

-- Past and current loans, dated around today.
INSERT INTO loans (copy_id, member_id, borrowed_on, due_on, returned_on) VALUES
  (1, 1, CURDATE() - INTERVAL 60 DAY, CURDATE() - INTERVAL 46 DAY, CURDATE() - INTERVAL 50 DAY),
  (1, 2, CURDATE() - INTERVAL 40 DAY, CURDATE() - INTERVAL 26 DAY, CURDATE() - INTERVAL 23 DAY),
  (7, 3, CURDATE() - INTERVAL 30 DAY, CURDATE() - INTERVAL 16 DAY, CURDATE() - INTERVAL 18 DAY),
  (1, 1, CURDATE() - INTERVAL 5 DAY, CURDATE() + INTERVAL 9 DAY, NULL),
  (5, 1, CURDATE() - INTERVAL 5 DAY, CURDATE() + INTERVAL 9 DAY, NULL),
  (3, 4, CURDATE() - INTERVAL 20 DAY, CURDATE() - INTERVAL 6 DAY, NULL);

-- Loan 2 came back three days late.
INSERT INTO fines (loan_id, amount) VALUES (2, 30.00);
