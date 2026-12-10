-- P12b: the payments database - a second PostgreSQL, standing in for the system that holds the
-- guests' money. PostgreSQL runs this file once, when the payments database is first created.
-- What each guest has. Nobody may spend money they do not have. A closed card cannot take a refund.
CREATE TABLE accounts (
    guest_email text          PRIMARY KEY,
    balance     numeric(10,2) NOT NULL CHECK (balance >= 0),
    closed      boolean       NOT NULL DEFAULT false
);
-- P12c: the card company's record of every request id it has decided. Asked again with the same id,
-- it answers from here and never acts twice. 'void' is a charge id refused for ever, before it arrived.
CREATE TABLE charges (
    request_id     text          PRIMARY KEY,
    reservation_id text          NOT NULL,
    guest_email    text          NOT NULL,
    kind           text          NOT NULL CHECK (kind IN ('charge', 'declined', 'refund', 'void')),
    amount         numeric(10,2) NOT NULL CHECK (amount >= 0)
);
INSERT INTO accounts (guest_email, balance) VALUES
    ('maya@example.com', 500),
    ('omar@example.com', 500),
    ('nora@example.com', 500),
    ('ali@example.com', 100);
-- P10's tools/burst books as guest1R7@example.com ... guest15R8@example.com. They get accounts too,
-- so it still books.
INSERT INTO accounts (guest_email, balance)
SELECT format('guest%s%s@example.com', night, room), 500
FROM generate_series(1, 15) AS night, unnest(ARRAY['R7', 'R8']) AS room;
