

// Use / create the database
use company_x_inventory;

// Clear previous data for a clean run
db.users.drop();
db.categories.drop();
db.items.drop();
db.orders.drop();

// 1) Insert users
db.users.insertMany([
  { _id: ObjectId(), name: "Alice Admin", email: "alice.admin@example.com", role: "admin", created_at: new Date() },
  { _id: ObjectId(), name: "Bob Buyer", email: "bob.buyer@example.com", role: "user", created_at: new Date() },
  { _id: ObjectId(), name: "Carol Customer", email: "carol@example.com", role: "user", created_at: new Date() }
]);

// 2) Insert categories
const electronicsId = ObjectId();
const booksId = ObjectId();
const stationeryId = ObjectId();

db.categories.insertMany([
  { _id: electronicsId, name: "Electronics", description: "Electronic gadgets and accessories" },
  { _id: booksId, name: "Books", description: "All kinds of books" },
  { _id: stationeryId, name: "Stationery", description: "Office and school supplies" }
]);

// 3) Insert items
const chargerId = ObjectId();
const notebookId = ObjectId();
const sqlBookId = ObjectId();

db.items.insertMany([
  { _id: chargerId, name: "USB-C Charger", description: "Fast charger 20W", price: 19.99, size: "small", stock_qty: 120, category_id: electronicsId, created_at: new Date() },
  { _id: notebookId, name: "Hardcover Notebook", description: "A5 lined notebook", price: 5.50, size: "medium", stock_qty: 300, category_id: stationeryId, created_at: new Date() },
  { _id: sqlBookId, name: "Intro to SQL", description: "Beginner SQL book", price: 25.00, size: "medium", stock_qty: 50, category_id: booksId, created_at: new Date() }
]);

// 4) Create an order for Bob (embed item snapshots and reference ids)
const bob = db.users.findOne({ email: "bob.buyer@example.com" });

const order1 = {
  _id: ObjectId(),
  user_id: bob._id,
  status: "pending",
  items: [
    { item_id: chargerId, name: "USB-C Charger", unit_price: 19.99, quantity: 2 },
    { item_id: notebookId, name: "Hardcover Notebook", unit_price: 5.50, quantity: 1 }
  ],
  total_amount: 19.99 * 2 + 5.50 * 1,
  created_at: new Date()
};

db.orders.insertOne(order1);

// ------------------
// MongoDB queries / operations
// ------------------

// 1) Find order with enriched item details (like JOIN) using aggregation + $lookup
db.orders.aggregate([
  { $match: { _id: order1._id } },
  { $unwind: "$items" },
  { $lookup: {
      from: "items",
      localField: "items.item_id",
      foreignField: "_id",
      as: "item_details"
  }},
  { $unwind: { path: "$item_details", preserveNullAndEmptyArrays: true } },
  { $group: {
      _id: "$_id",
      user_id: { $first: "$user_id" },
      status: { $first: "$status" },
      created_at: { $first: "$created_at" },
      total_amount: { $first: "$total_amount" },
      items: { $push: { snapshot: "$items", current: "$item_details" } }
  }}
]).pretty();

// 2) List items with category names
db.items.aggregate([
  { $lookup: { from: "categories", localField: "category_id", foreignField: "_id", as: "category" } },
  { $unwind: "$category" },
  { $project: { name: 1, price: 1, size: 1, stock_qty: 1, "category.name": 1 } }
]).pretty();

// 3) Admin approves the order (update order doc)
const alice = db.users.findOne({ email: "alice.admin@example.com" });
db.orders.updateOne({ _id: order1._id }, { $set: { status: "approved", approved_by_admin_id: alice._id, approved_at: new Date() } });

// 4) Decrement stock for items in the order
const updatedOrder = db.orders.findOne({ _id: order1._id });
updatedOrder.items.forEach(it => {
  db.items.updateOne({ _id: it.item_id }, { $inc: { stock_qty: -it.quantity } });
});

// 5) Remove an order (example delete)
db.orders.deleteOne({ _id: order1._id });

// 6) Remove an item only if not referenced in any order (safe delete)
const isInAnyOrder = db.orders.findOne({ "items.item_id": sqlBookId });
if (!isInAnyOrder) {
  db.items.deleteOne({ _id: sqlBookId });
}

// 7) Example: Get all orders with customer name and items expanded
db.orders.aggregate([
  { $lookup: { from: "users", localField: "user_id", foreignField: "_id", as: "customer" } },
  { $unwind: "$customer" },
  { $unwind: "$items" },
  { $lookup: { from: "items", localField: "items.item_id", foreignField: "_id", as: "item_details" } },
  { $unwind: { path: "$item_details", preserveNullAndEmptyArrays: true } },
  { $group: {
      _id: "$_id",
      customer: { $first: "$customer.name" },
      status: { $first: "$status" },
      total_amount: { $first: "$total_amount" },
      items: { $push: { quantity: "$items.quantity", unit_price: "$items.unit_price", item_name: "$item_details.name" } }
  }}
]).pretty();
