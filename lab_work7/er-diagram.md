# ER-диаграмма маркетплейса

На диаграмме приведены базовые типы столбцов. Длина строк, точность чисел, ограничения и составной уникальный ключ отзывов указаны в [словаре данных](словарь_данных.md). Тип `timestamptz` обозначает дату и время с часовым поясом.

```mermaid
erDiagram
    users ||--o| sellers : "user_id"
    categories |o--o{ categories : "parent_id"
    sellers ||--o{ products : "seller_id"
    categories ||--o{ products : "category_id"
    products ||--o| stock : "product_id"
    users ||--o{ carts : "user_id"
    carts ||--o{ cart_items : "cart_id"
    products ||--o{ cart_items : "product_id"
    users ||--o{ addresses : "user_id"
    users ||--o{ orders : "user_id"
    orders ||--o{ order_items : "order_id"
    products ||--o{ order_items : "product_id"
    orders ||--o{ payments : "order_id"
    orders ||--o{ deliveries : "order_id"
    addresses ||--o{ deliveries : "address_id"
    users ||--o{ reviews : "user_id"
    products ||--o{ reviews : "product_id"
    products ||--o{ product_price_audit : "product_id"

    users {
        integer id PK
        character full_name
        character email UK
        character phone
        character role
        timestamptz created_at
    }

    sellers {
        integer id PK
        integer user_id FK, UK
        character store_name
        text description
        timestamptz created_at
    }

    categories {
        integer id PK
        integer parent_id FK
        character name
    }

    products {
        integer id PK
        integer seller_id FK
        integer category_id FK
        character title
        text description
        numeric price
        boolean is_active
        timestamptz created_at
        jsonb attributes
    }

    stock {
        integer product_id PK, FK
        integer quantity
        timestamptz updated_at
    }

    carts {
        integer id PK
        integer user_id FK
        timestamptz created_at
    }

    cart_items {
        integer cart_id PK, FK
        integer product_id PK, FK
        integer quantity
    }

    addresses {
        integer id PK
        integer user_id FK
        character city
        character street
        character house
        character apartment
    }

    orders {
        integer id PK
        integer user_id FK
        character status
        numeric total_amount
        timestamptz created_at
    }

    order_items {
        integer order_id PK, FK
        integer product_id PK, FK
        integer quantity
        numeric unit_price
    }

    payments {
        integer id PK
        integer order_id FK
        numeric amount
        character status
        timestamptz paid_at
    }

    deliveries {
        integer id PK
        integer order_id FK
        integer address_id FK
        boolean is_delivered
        character delivery_status
        timestamptz delivery_date
    }

    reviews {
        integer id PK
        integer user_id FK
        integer product_id FK
        integer score
        text comment
        timestamptz created_at
    }

    product_price_audit {
        integer id PK
        integer product_id FK
        numeric old_price
        numeric new_price
        timestamptz changed_at
        text changed_by
    }
```
